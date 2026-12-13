import XCTest
import SwiftData
import WebKit
import Synchronization
@testable import Cove

@MainActor
final class UpgradeTests: XCTestCase {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: BookmarkSite.self, FavoriteVideo.self, ReadingHistory.self, NASConfig.self, OfflineItem.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testMainJSONImportsTwiceWithoutLosingLocalRecords() throws {
        // Frozen JSON independent of the current encoder.
        let data = Data(#"""
        {
          "schemaVersion":1, "exportDate":"2025-02-03T04:05:06Z",
          "settings":{"readerFontSize":17,"readerTheme":"dark","contentBlockerEnabled":true},
          "sites":[{"id":"00000000-0000-0000-0000-000000000001","name":"旧站","urlString":"https://news.example/",
                    "category":"新闻","note":"保留","sortOrder":3}],
          "siteDefinitions":[], "nasConfigs":[],
          "favorites":[{"id":"00000000-0000-0000-0000-000000000002","title":"图文","pageURL":"https://news.example/a",
                        "thumbnail":"https://news.example/t.jpg","isArticle":true,"isPinned":true,"pinOrder":2}]
        }
        """#.utf8)
        let container = try makeContainer()
        let context = container.mainContext
        let existing = BookmarkSite(name: "本地", urlString: "https://local.example/")
        context.insert(existing)
        let backup = try ConfigBackup.decode(data)
        try backup.mergeImport(into: context)
        try backup.mergeImport(into: context)
        let result = try ConfigBackup.captureAll(context: context)
        XCTAssertEqual(Set(result.sites.map(\.id)), [existing.id, backup.sites[0].id])
        XCTAssertEqual(result.favorites?.count, 1)
        XCTAssertEqual(result.favorites?.first?.id, backup.favorites?.first?.id)
        XCTAssertEqual(result.favorites?.first?.thumbnail, "https://news.example/t.jpg")
        XCTAssertEqual(result.favorites?.first?.pinOrder, 2)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.json()) as? [String: Any])
        XCTAssertNotNil(json["exportDate"])
        XCTAssertNil(json["bookmarks"])
        XCTAssertNil(json["exportedAt"])
    }

    func testRejectsRebindingSavedPasswordAndRollsBack() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let nas = NASConfig(name: "本地", host: "nas.example", username: "test", shareName: "share")
        context.insert(nas)
        try context.save()
        NASKeychain.save(password: "fixture", for: nas.id)
        defer { NASKeychain.delete(for: nas.id) }
        var backup = try ConfigBackup.captureAll(context: context)
        backup.nasConfigs[0].host = "other.example"
        XCTAssertThrowsError(try backup.mergeImport(into: context))
        XCTAssertEqual(nas.host, "nas.example")
        XCTAssertEqual(NASKeychain.load(for: nas.id), "fixture")
    }

    func testArticleFeedDeduplicatesAndSnapshotSurvivesBackup() async throws {
        let server = try ArticleFixtureServer(routes: ["/": ("text/html", Data("<body>demo</body>".utf8))])
        defer { withExtendedLifetime(server) {} }
        let session = WebSession()
        defer { session.cancel() }
        let url = try XCTUnwrap(URL(string: server.url + "/"))
        let article = #"{title:'A',url:'/a',article:{blocks:[{type:'paragraph',text:'正文'}]}}"#
        let rule = SiteRule(id: "feed", role: "catalog", contentType: "article", load: SiteLoad(mode: "webView"),
            extract: SiteExtraction(expression: "[\(article)]"),
            pagination: SitePagination(mode: "ajax", script: "window.done=true; return JSON.stringify([\(article),{title:'B',url:'/b'}])", hasMoreExpression: "!window.done"))
        let def = SiteDefinition(id: "news", name: "新闻", match: SiteMatch(hosts: ["127.0.0.1"]),
            entries: [SiteEntry(id: "news", name: "新闻", path: url.absoluteString, category: "news")], rules: [rule])
        session.loadCatalog(url: url, parser: SiteParserRegistry.parser(definition: def, rule: rule))
        for _ in 0..<250 where session.catalogState.isActive { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.canLoadMore)
        session.loadNextPage()
        for _ in 0..<250 where session.isLoadingMore { try await Task.sleep(for: .milliseconds(20)) }
        guard case .done(let items) = session.catalogState else { return XCTFail("未加载图文") }
        XCTAssertEqual(items.map(\.title), ["A", "B"])
        XCTAssertFalse(session.canLoadMore)
        let container = try makeContainer()
        let fav = FavoriteVideo(title: "A", pageURLString: url.absoluteString, isArticle: true)
        fav.articleSnapshot = try XCTUnwrap(items.first?.articleSnapshot)
        container.mainContext.insert(fav)
        let backup = try ConfigBackup.captureAll(context: container.mainContext)
        let target = try makeContainer()
        try ConfigBackup.decode(backup.json()).mergeImport(into: target.mainContext)
        let imported = try target.mainContext.fetch(FetchDescriptor<FavoriteVideo>())
        let snapshot = try XCTUnwrap(imported.first?.articleSnapshot)
        let document = try ArticleDocument.decode(snapshot, base: url, fallbackTitle: "A")
        XCTAssertEqual(String(try XCTUnwrap(document.blocks.first).text.characters), "正文")
    }

    func testDelayedVideoUsesSamePageAndCancelsOnDismissal() async throws {
        let visits = Mutex(0)
        let server = try ArticleFixtureServer { path in
            guard path == "/" else { return nil }
            visits.withLock { $0 += 1 }
            return ("text/html", Data("<body>demo</body>".utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let url = try XCTUnwrap(URL(string: server.url + "/"))
        let session = WebSession()
        defer { session.cancel(); WebSession.clearVideoCache() }
        let first = await session.extractVideo(url: url, definitionID: nil)
        XCTAssertNil(first)
        _ = try await session.webView.evaluateJavaScript("setTimeout(()=>{document.body.innerHTML='<video preload=none src=/movie.mp4></video>'},150); true")
        let result = await session.extractVideo(url: url, definitionID: nil, observeCurrentPage: true)
        XCTAssertEqual(result?.streamURL.path, "/movie.mp4")
        XCTAssertEqual(visits.withLock { $0 }, 1)
        _ = try await session.webView.evaluateJavaScript("document.body.innerHTML=''; true")
        let task = Task { await session.extractVideo(url: url, definitionID: nil, observeCurrentPage: true) }
        try await Task.sleep(for: .milliseconds(100))
        session.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
    }

    func testSMBShortReadsDoNotSilentlyTruncate() async throws {
        struct Source: SMBRangeSource {
            let truncate: Bool
            func fileSize(at path: String) async throws -> Int64 { 5 }
            func readRange(at path: String, offset: UInt64, length: Int) async throws -> Data {
                if truncate && offset > 0 { return Data() }
                return Data(repeating: 1, count: min(length, 2))
            }
        }
        let full = try await SMBFileRead.data(from: Source(truncate: false), path: "/demo")
        XCTAssertEqual(full.count, 5)
        do {
            _ = try await SMBFileRead.data(from: Source(truncate: true), path: "/demo")
            XCTFail("未检测到意外截断")
        } catch SMBError.invalidRange {}
    }
}

extension UpgradeTests {
    func testNASHistorySurvivesTemporaryDownloadsAndKeepsServersSeparate() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let path = "/books/novel.txt"
        let a = UUID().uuidString, b = UUID().uuidString
        for server in [a, b] {
            ReadingHistory.recordProgress(in: context, title: "书", filePath: path, fileType: .txt, progress: 0.2, nasConfigID: server)
        }
        let saved = try XCTUnwrap(ReadingHistory.find(in: context, filePath: path, fileType: .txt, nasConfigID: a))
        ReadingHistory.recordProgress(in: context, historyItem: saved, title: "书", filePath: "/tmp/cache.txt", fileType: .txt, progress: 0.7)
        XCTAssertEqual(saved.filePath, path)
        XCTAssertNil(ReadingHistory.find(in: context, filePath: path, fileType: .txt))
        let backup = try ConfigBackup.captureAll(context: context)
        let destination = try makeContainer()
        defer { withExtendedLifetime(destination) {} }
        let target = destination.mainContext
        try ConfigBackup.decode(backup.json()).mergeImport(into: target)
        XCTAssertEqual(ReadingHistory.find(in: target, filePath: path, fileType: .txt, nasConfigID: a)?.progress, 0.7)
        XCTAssertEqual(ReadingHistory.find(in: target, filePath: path, fileType: .txt, nasConfigID: b)?.progress, 0.2)
    }

    func testChaptersRespectUnicodeAndReaderFileLimit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = "第一章 海岸\n🌊 海边\n第二章 山林\n正文\nChapter 3\nEnd"
        try Data(text.utf8).write(to: url)
        XCTAssertThrowsError(try ReaderFile.read(url, limit: 4))
        let loaded = try await TextPaginator.load(url)
        XCTAssertEqual(loaded.chapters.map(\.title), ["第一章 海岸", "第二章 山林", "Chapter 3"])
        let pages = await TextPaginator.paginate(text: text, font: .systemFont(ofSize: 17), lineSpacing: 8,
            containerSize: CGSize(width: 200, height: 90), insets: .zero, chapters: loaded.chapters)
        var chapters = loaded.chapters
        TextPaginator.assignPageIndices(chapters: &chapters, pages: pages)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertGreaterThan(chapters.last?.pageIndex ?? 0, 0)
    }

    func testDamagedSiteStoreIsNeverSilentlyReplaced() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data("[{".utf8)
        try original.write(to: file)
        let store = SiteDefinitionStore(storageURL: file)
        XCTAssertNotNil(store.loadFailure)
        XCTAssertThrowsError(try store.replace([]))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testWebTextLimitAndURLCredentials() async throws {
        XCTAssertNil(WebURLSafety.resolveURL("https://user:pass@media.example/", relativeTo: nil))
        let server = try ArticleFixtureServer(routes: ["/": ("text/plain", Data(repeating: 32, count: 128))])
        defer { withExtendedLifetime(server) {} }
        let url = try XCTUnwrap(URL(string: server.url + "/"))
        do {
            _ = try await WebURLSafety.fetchTextData(URLRequest(url: url), limit: 16)
            XCTFail("未拦截过大的响应")
        } catch let error as URLError { XCTAssertEqual(error.code, .dataLengthExceedsMaximum) }
    }
}

extension UpgradeTests {
    func testDeletedSeedsStayDeletedAfterReopeningStore() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = directory.appendingPathComponent("sites.json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            SiteParserRegistry.replaceDefinitions(SiteDefinitionStore.shared.definitions)
        }
        let bundle = Bundle(for: Self.self)
        let first = SiteDefinitionStore(storageURL: file)
        first.initialize(context: context, freshInstall: true, defaults: defaults, bundle: bundle)
        XCTAssertFalse(first.definitions.isEmpty)
        let bookmarks = try context.fetch(FetchDescriptor<BookmarkSite>())
        XCTAssertFalse(bookmarks.isEmpty)
        for site in bookmarks { context.delete(site) }
        try context.save()
        try first.replace([])
        let reopened = SiteDefinitionStore(storageURL: file)
        reopened.initialize(context: context, freshInstall: false, defaults: defaults, bundle: bundle)
        XCTAssertTrue(reopened.definitions.isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookmarkSite>()), 0)
    }

    func testMergeKeepsFavoriteIdentityAcrossDevices() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let saved = FavoriteVideo(title: "原记录", pageURLString: "https://media.example/film")
        context.insert(saved)
        let id = saved.id
        var backup = try ConfigBackup.captureAll(context: context)
        backup.favorites?[0].id = UUID()
        backup.favorites?[0].title = "已更新"
        backup.favorites?[0].addedAt = Date().addingTimeInterval(60)
        try backup.mergeImport(into: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteVideo>()), 1)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.title, "已更新")
    }
}
