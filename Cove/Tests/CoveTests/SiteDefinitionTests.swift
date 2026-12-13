import Synchronization
import XCTest
import WebKit
@testable import Cove

@MainActor
final class SiteDefinitionTests: XCTestCase {
    func testCategorySelectionMatchesOneResolvedURL() throws {
        let base = try XCTUnwrap(URL(string: "https://media.example/"))
        let root = SiteParserCategory(name: "全部", urlString: "/")
        let action = SiteParserCategory(name: "动作", urlString: "action/")
        let filtered = SiteParserCategory(name: "精选", urlString: "/action/?sort=top")
        let categories = [root, action, filtered]
        for category in categories {
            let url = try XCTUnwrap(category.url(relativeTo: base))
            XCTAssertEqual(categories.filter { $0.matches(url.absoluteString, relativeTo: base) }, [category])
        }
        XCTAssertTrue(root.matches("https://media.example", relativeTo: base))
        XCTAssertFalse(action.matches("https://other.example/action/", relativeTo: base))
        XCTAssertFalse(action.matches("https://media.example/archive/action/", relativeTo: base))
    }

    private func demoFixture() throws -> SiteDefinition {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "demo", withExtension: "site", subdirectory: "Sites"))
        return try SiteDefinition.decode(String(contentsOf: url, encoding: .utf8))
    }

    func testSchemaVersion1RoundTripAndPathRouting() throws {
        let def = try demoFixture()
        XCTAssertEqual(def.schemaVersion, 1)
        XCTAssertEqual(try SiteDefinition.decode(def.yaml()), def)
        XCTAssertEqual(def.rule(for: URL(string: "https://media.example/books/")!, role: "catalog")?.contentType, "comic")
        XCTAssertEqual(def.rule(for: URL(string: "https://media.example/latest/")!, role: "catalog")?.contentType, "video")
        XCTAssertNil(def.rule(for: URL(string: "https://media.example/other/")!, role: "catalog"))
    }

    func testRejectsUnknownDuplicateKeysAndUnsupportedVersions() throws {
        let yaml = try demoFixture().yaml()
        XCTAssertThrowsError(try SiteDefinition.decode(yaml + "unknownKey: true\n"))
        XCTAssertThrowsError(try SiteDefinition.decode(yaml + "id: duplicate\n"))

        var bad = try demoFixture()
        bad.schemaVersion = 99
        XCTAssertThrowsError(try bad.validate())

        bad = try demoFixture()
        bad.match.hostPattern = "["
        XCTAssertThrowsError(try bad.validate())
    }

    func testDomainBoundaryMatchingAndPortalResolution() throws {
        let match = SiteMatch(hosts: ["media.example"], includeSubdomains: true)
        XCTAssertTrue(match.matches(URL(string: "https://media.example/")!))
        XCTAssertTrue(match.matches(URL(string: "https://cdn.media.example/")!))
        XCTAssertFalse(match.matches(URL(string: "https://media.example.attacker.example/")!))

        let portal = SitePortal(url: "https://portal.example/", base64Pattern: #"atob\(['"]([A-Za-z0-9+/=]+)['"]\)"#, excludedHosts: ["ads.example"])
        let html = "atob('\(Data("<a href=\"https://ads.example\">ad</a><a href=\"https://next.example\">ok</a>".utf8).base64EncodedString())')"
        let resolved = SitePortalResolver.resolve(in: html, portal: URL(string: "https://portal.example/")!,
                                                  target: URL(string: "https://old.example/watch/1")!, config: portal)
        XCTAssertEqual(resolved?.absoluteString, "https://next.example/watch/1")
    }

    func testAESDecryptionForImageTransform() throws {
        // 16-byte plaintext padded with PKCS7 encrypted or tested via empty/invalid guards
        let bad = SiteCrypto.decrypt(Data([1, 2, 3]), key: Data(repeating: 0x41, count: 16), iv: Data(repeating: 0x42, count: 16))
        XCTAssertNil(bad)
        let badIV = SiteCrypto.decrypt(Data(repeating: 0, count: 16), key: Data(repeating: 0x41, count: 16), iv: Data(repeating: 0x42, count: 8))
        XCTAssertNil(badIV)
    }

    func testStripResourceTagsPreservesPaginationLinksOnly() {
        let html = """
        <head>
          <link rel="stylesheet" href="/app.css">
          <link rel="next" href="/list/2/">
          <LINK REL='prev' HREF='/list/1/'>
          <script src="/app.js"></script>
        </head>
        """
        let stripped = WebURLSafety.stripResourceTags(html)
        XCTAssertFalse(stripped.contains("stylesheet"))
        XCTAssertFalse(stripped.contains("<script"))
        XCTAssertTrue(stripped.contains(#"rel="next""#))
        XCTAssertTrue(stripped.contains(#"REL='prev'"#))
    }

    func testCatalogRetriesEmptyNextPage() async throws {
        let html = """
        <html><head><link rel="next" href="/p2"></head><body>
        <article><h1>本地文章</h1><p>第一段正文。</p></article>
        <div class="card"><a href="/v/1"><img src="/t/1.jpg"><h3 class="title">示例视频</h3></a><span class="duration">03:21</span></div>
        </body></html>
        """
        let retry = Mutex(false)
        let server = try ArticleFixtureServer { path in
            let mime = "text/html; charset=utf-8"
            if path == "/ready" { return (mime, Data("<title>ready</title>".utf8)) }
            if path == "/" { return (mime, Data(html.utf8)) }
            guard path == "/p2" else { return nil }
            let ready = retry.withLock { $0 }
            let page = ready ? html.replacingOccurrences(of: "/v/1", with: "/v/2") : "<html><body></body></html>"
            return (mime, Data(page.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let baseURL = try XCTUnwrap(URL(string: server.url + "/"))

        let def = SiteDefinition(
            id: "test.local",
            name: "Local Demo",
            match: SiteMatch(hosts: ["127.0.0.1"]),
            entries: [SiteEntry(id: "main", name: "Main", path: baseURL.absoluteString, category: "video")],
            rules: [
                SiteRule(
                    id: "catalog", role: "catalog", contentType: "video",
                    load: SiteLoad(mode: "webView"),
                    extract: SiteExtraction(items: ".card", fields: [
                        "title": SiteField(selector: ".title", text: true),
                        "url": SiteField(selector: "a", attribute: "href"),
                        "thumbnail": SiteField(selector: "img", attribute: "src"),
                        "duration": SiteField(selector: ".duration", text: true)
                    ]),
                    pagination: SitePagination(mode: "nextLink", selector: "link[rel=next]", attribute: "href")
                ),
                SiteRule(
                    id: "article", role: "article",
                    load: SiteLoad(mode: "webView"),
                    extract: SiteExtraction(fields: [
                        "title": SiteField(selector: "h1", text: true),
                        "blocks": SiteField(selector: "article", content: true)
                    ])
                )
            ]
        )

        let session = WebSession()
        defer { session.cancel() }
        // Start the simulator's WebKit processes before measuring real pagination.
        // A separate route leaves the catalog and its empty second page untouched.
        let browser = session.webView
        let readyURL = baseURL.appendingPathComponent("ready")
        browser.load(URLRequest(url: readyURL))
        let deadline = ContinuousClock.now + .seconds(60)
        while browser.isLoading || browser.url != readyURL || browser.title != "ready" {
            guard ContinuousClock.now < deadline else { return XCTFail("WebKit did not load the fixture readiness page") }
            try await Task.sleep(for: .milliseconds(50))
        }

        let parser = SiteParserRegistry.parser(definition: def, rule: def.rules[0])
        session.loadCatalog(url: baseURL, parser: parser)
        try await session.waitForCatalog()

        guard case .done(let items) = session.catalogState else {
            return XCTFail("Catalog did not finish loading")
        }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.title, "示例视频")
        XCTAssertEqual(items.first?.duration, "03:21")
        XCTAssertEqual(items.first?.pageURL.path, "/v/1")

        for attempt in 1...2 {
            XCTAssertTrue(session.canLoadMore)
            retry.withLock { $0 = attempt == 2 }
            session.loadNextPage()
            try await session.waitForCatalog()
            XCTAssertFalse(session.isLoadingMore)
            XCTAssertEqual(session.paginationFailed, attempt == 1)
            XCTAssertEqual(session.currentPage, attempt)
        }
        XCTAssertFalse(session.canLoadMore)
        guard case .done(let pages) = session.catalogState else { return XCTFail("Missing pages") }
        XCTAssertEqual(pages.map { $0.pageURL.path }, ["/v/1", "/v/2"])
    }
}

extension WebSession {
    // Allow a cold simulator to launch WebKit and complete navigation and extraction.
    func waitForCatalog() async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while catalogState.isActive || isLoadingMore {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }
        if case .failed(let reason) = catalogState { throw SiteDefinitionError.invalid(reason) }
    }
}
