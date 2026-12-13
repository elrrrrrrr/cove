import SwiftUI
import SwiftData

@main
struct CoveApp: App {
    @State private var library = Result { try Library() }

    var body: some Scene {
        WindowGroup {
            switch library {
            case .success(let library):
                CoveTabs(freshInstall: library.freshInstall)
                    .modelContainer(library.container)
            case .failure(let error):
                ContentUnavailableView {
                    Label("无法打开资料库", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("重试") { self.library = Result { try Library() } }
                }
            }
        }
    }

    private struct Library {
        let container: ModelContainer
        let freshInstall: Bool

        init() throws {
            let storage = try LocalAppStorage.prepareModelStore()
            freshInstall = storage.freshInstall
            container = try ModelContainer(
                for: BookmarkSite.self, FavoriteVideo.self, ReadingHistory.self, OfflineItem.self, NASConfig.self,
                configurations: ModelConfiguration(url: storage.url)
            )
        }
    }
}

private struct CoveTabs: View {
    let freshInstall: Bool
    @Environment(\.modelContext) private var context
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .cinemaDark
    @State private var store = SiteDefinitionStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeTab = 0

    var body: some View {
        TabView(selection: $activeTab) {
            Tab("主页", systemImage: "house.fill", value: 0) {
                HomeView()
            }
            Tab("收藏", systemImage: "heart.fill", value: 1) {
                LibraryView()
            }
            Tab("NAS", systemImage: "externaldrive.connected.to.line.below.fill", value: 2) {
                NASRootView()
            }
            Tab("设置", systemImage: "gearshape.fill", value: 3) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .preferredColorScheme(theme.colorScheme)
        .tint(.accentColor)
        .overlay(alignment: .top) { ToastOverlay() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            store.initialize(context: context, freshInstall: freshInstall)
            guard store.loadFailure == nil else { return }
            await FolderSyncManager.shared.runWhileActive(context: context)
        }
        .onOpenURL { url in
            guard url.pathExtension.lowercased() == "site" else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let def = try? SiteDefinition.decode(text) {
                store.pendingImport = def
                activeTab = 3
            }
        }
    }
}
