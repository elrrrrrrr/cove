import SwiftUI
import AVKit
import AVFoundation
import SwiftData

struct MediaPlayerView: View {
    enum Source {
        case web(item: ParsedItem, definitionID: String?)
        case localVideo(url: URL, history: ReadingHistory?)
        case nasVideo(entries: [NASFileEntry], initialIndex: Int, clientID: String, configID: String?)
        case localAudio(url: URL, title: String)
        case nasAudio(entries: [NASFileEntry], initialIndex: Int, clientID: String)
    }

    let source: Source

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var session = WebSession()
    @State private var player: AVPlayer?
    @State private var webResult: VideoResult?
    @State private var webFailed = false
    @State private var observationID = UUID()
    @State private var isPlaying = false
    @State private var showInspect = false
    @State private var activeTitle = ""
    @State private var activePageURL: URL?
    @State private var nasIndex = 0
    @State private var tempFile: URL?
    @State private var hasStarted = false
    @State private var loadTask: Task<Void, Never>?
    @State private var audioTime: Double = 0
    @State private var audioDuration: Double = 0
    @State private var timeObserver: Any?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            contentBody
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .background(PlayerLifetime(player: player, onDismantle: cleanup))
        .task {
            guard !hasStarted else { return }
            hasStarted = true
            await start()
        }
        .sheet(isPresented: $showInspect) {
            if let req = session.originalRequest ?? activePageURL.map({ URLRequest(url: $0) }) {
                ParsingWebViewSheet(webView: session.webView, request: req)
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch source {
        case .web(let item, _):
            videoPlayerScaffold {
                if webResult != nil, player != nil {
                    AVPlayerSurface(player: $player) { advanceEpisode() }
                        .accessibilityIdentifier("player.surface")
                } else if webFailed {
                    let url = activePageURL ?? item.pageURL
                    ParsingWebViewHost(webView: session.webView)
                        .task(id: observationID) {
                            await loadWebVideo(url: url, title: item.title, thumbnail: item.thumbnail,
                                               defID: defID, observeCurrentPage: true)
                        }
                        .overlay(alignment: .bottom) {
                            Button("重试解析", systemImage: "arrow.clockwise") {
                                if session.webView.url == nil { session.webView.load(URLRequest(url: url)) }
                                observationID = UUID()
                            }
                            .buttonStyle(.borderedProminent)
                            .padding()
                        }
                } else {
                    ambientLoadingView(item: item)
                }
            }
        case .localVideo, .nasVideo:
            videoPlayerScaffold {
                if player != nil {
                    AVPlayerSurface(player: $player, onEnded: nil)
                        .accessibilityIdentifier("player.surface")
                } else {
                    ProgressView("加载视频…").tint(.white)
                }
            }

        case .localAudio, .nasAudio:
            audioPlayerBody
        }
    }

    private var defID: String? {
        if case .web(_, let d) = source { return d }
        return nil
    }

    private func videoPlayerScaffold<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: webFailed ? [] : .all)
            .overlay(alignment: .top) {
                VStack(alignment: .trailing, spacing: 12) {
                    HStack {
                        Spacer()
                        closeButton
                    }
                    if case .nasVideo(let entries, _, _, _) = source, entries.count > 1 {
                        HStack(spacing: 12) {
                            Button { selectNASVideo(at: nasIndex - 1) } label: { Image(systemName: "chevron.left") }
                                .disabled(nasIndex <= 0)
                            Text("\(nasIndex + 1)/\(entries.count)").font(.caption.monospacedDigit())
                            Button { selectNASVideo(at: nasIndex + 1) } label: { Image(systemName: "chevron.right") }
                                .disabled(nasIndex >= entries.count - 1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8)
        }
    }

    private var closeButton: some View {
        Button { closePlayback() } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .glassEffect(.regular, in: Circle())
        }
        .accessibilityIdentifier("player.close")
        .accessibilityLabel("返回")
    }

    private func ambientLoadingView(item: ParsedItem) -> some View {
        GeometryReader { geo in
            ZStack {
                CoveImage(url: item.thumbnail, referer: item.pageURL, definitionID: defID)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped().blur(radius: 28).overlay(.black.opacity(0.62))
                VStack(spacing: 22) {
                    if item.thumbnail != nil {
                        CoveImage(url: item.thumbnail, referer: item.pageURL, definitionID: defID, contentMode: .fit)
                            .frame(maxWidth: 300, maxHeight: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("解析视频地址中…").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    }
                    ItemTitleView(title: item.title, titleImage: item.titleImage, referer: item.pageURL,
                                  definitionID: defID, font: .headline, fontSize: 17,
                                  foregroundColor: .white, alignment: .center)
                        .padding(.horizontal, 28)
                    Button("查看原始网页", systemImage: "safari") { showInspect = true }
                        .buttonStyle(.bordered).tint(.white)
                }
            }
        }
    }

    private var audioPlayerBody: some View {
        VStack(spacing: 28) {
            HStack {
                closeButton.padding(.leading, 16).padding(.top, 12)
                Spacer()
            }
            Spacer()
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .frame(width: 220, height: 220)
                .overlay { Image(systemName: "waveform").font(.system(size: 64)).foregroundStyle(.white.opacity(0.85)) }
            Text(activeTitle).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(2).padding(.horizontal)
            VStack(spacing: 8) {
                Slider(value: Binding(
                    get: { audioTime },
                    set: { player?.seek(to: CMTime(seconds: $0, preferredTimescale: 600)) }
                ), in: 0...max(audioDuration, 1))
                HStack {
                    Text(formatTime(audioTime)); Spacer(); Text(formatTime(audioDuration))
                }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }.padding(.horizontal, 32)
            HStack(spacing: 36) {
                if case .nasAudio(let entries, _, _) = source {
                    Button { selectNASAudio(at: nasIndex - 1) } label: { Image(systemName: "backward.fill").font(.title2) }
                        .disabled(nasIndex <= 0)
                    Button { toggleAudioPlay() } label: { Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 60)) }
                    Button { selectNASAudio(at: nasIndex + 1) } label: { Image(systemName: "forward.fill").font(.title2) }
                        .disabled(nasIndex >= entries.count - 1)
                } else {
                    Button { toggleAudioPlay() } label: { Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 60)) }
                }
            }.foregroundStyle(.white)
            Spacer()
        }
    }

    // MARK: - Playback Control

    private func start() async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        switch source {
        case .web(let item, let d):
            activeTitle = item.title; activePageURL = item.pageURL
            await loadWebVideo(url: item.pageURL, title: item.title, thumbnail: item.thumbnail, defID: d)
        case .localVideo(let url, let history):
            activeTitle = url.deletingPathExtension().lastPathComponent
            let item = AVPlayerItem(url: url)
            let p = AVPlayer(playerItem: item)
            player = p
            if let f = history?.clampedFraction, f > 0, f < 0.99,
               let dur = try? await item.asset.load(.duration), dur.seconds.isFinite, dur.seconds > 0 {
                await p.seek(to: CMTime(seconds: dur.seconds * f, preferredTimescale: 600))
            }
            guard hasStarted, !Task.isCancelled else { return }
            p.play()
        case .nasVideo(_, let initialIndex, _, _):
            selectNASVideo(at: initialIndex)
        case .localAudio(let url, let title):
            activeTitle = title
            startAudio(item: AVPlayerItem(url: url))
        case .nasAudio(_, let initialIndex, _):
            selectNASAudio(at: initialIndex)
        }
    }

    private func loadWebVideo(url: URL, title: String, thumbnail: URL?, defID: String?, observeCurrentPage: Bool = false) async {
        activePageURL = url
        if let result = await session.extractVideo(url: url, definitionID: defID, observeCurrentPage: observeCurrentPage) {
            guard hasStarted, !Task.isCancelled else { return }
            webResult = result
            let saved = ReadingHistory.find(in: context, url: url.absoluteString, fileType: .video)?.progress ?? 0
            let asset = result.headers.isEmpty ? AVURLAsset(url: result.streamURL)
                : AVURLAsset(url: result.streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": result.headers])
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            if saved > 2 { await p.seek(to: CMTime(seconds: saved, preferredTimescale: 600)) }
            guard hasStarted, !Task.isCancelled else { return }
            player = p; p.play()
            let finalTitle = result.episodeNumber.map { "\(result.title ?? title) · 第\($0)集" } ?? title
            ReadingHistory.recordProgress(
                in: context, title: finalTitle, url: url.absoluteString, fileType: .video,
                progress: saved, thumbnailURLString: thumbnail?.absoluteString, definitionID: defID, updateTitle: true
            )
        } else if hasStarted && !Task.isCancelled {
            webFailed = true
        }
    }

    private func advanceEpisode() {
        guard hasStarted, case .web(let item, let d) = source, let nextURL = webResult?.nextPageURL else { return }
        saveCurrentProgress(); player?.pause(); player = nil; webResult = nil; webFailed = false
        loadTask?.cancel()
        loadTask = Task { await loadWebVideo(url: nextURL, title: item.title, thumbnail: item.thumbnail, defID: d) }
    }

    private func selectNASVideo(at next: Int) {
        guard case .nasVideo(let entries, _, _, _) = source, entries.indices.contains(next) else { return }
        saveCurrentProgress()
        teardownNASPlayer()
        nasIndex = next
        loadTask?.cancel()
        loadTask = Task { await playNASVideo(at: next) }
    }

    private func playNASVideo(at index: Int) async {
        guard case .nasVideo(let entries, _, let clientID, let configID) = source, entries.indices.contains(index),
              let client = await SMBClientRegistry.shared.client(for: clientID),
              hasStarted, index == nasIndex, !Task.isCancelled else { return }
        teardownNASPlayer()
        let entry = entries[index]
        activeTitle = entry.name
        let item: AVPlayerItem
        if SMBStreamLoader.supportsVideo(path: entry.path) {
            item = SMBStreamLoader.makePlayerItem(client: client, remotePath: entry.path)
        } else {
            do {
                let url = try await client.temporaryFile(for: entry.path)
                guard hasStarted, index == nasIndex, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                tempFile = url
                item = AVPlayerItem(url: url)
            } catch {
                if !Task.isCancelled { ToastCenter.shared.show("无法加载视频"); closePlayback() }
                return
            }
        }
        let p = AVPlayer(playerItem: item)
        if let configID,
           let fraction = ReadingHistory.find(in: context, filePath: entry.path, fileType: .video, nasConfigID: configID)?.clampedFraction,
           fraction > 0, fraction < 0.99, let duration = try? await item.asset.load(.duration), duration.seconds.isFinite {
            await p.seek(to: CMTimeMultiplyByFloat64(duration, multiplier: fraction))
        }
        guard hasStarted, !Task.isCancelled, index == nasIndex else { p.stopAndDetach(); return }
        player = p
        p.play()
    }

    private func selectNASAudio(at next: Int) {
        guard case .nasAudio(let entries, _, _) = source, entries.indices.contains(next) else { return }
        nasIndex = next
        loadTask?.cancel()
        loadTask = Task { await playNASAudio(at: next) }
    }

    private func playNASAudio(at index: Int) async {
        guard case .nasAudio(let entries, _, let clientID) = source, entries.indices.contains(index),
              let client = await SMBClientRegistry.shared.client(for: clientID),
              hasStarted, index == nasIndex, !Task.isCancelled else { return }
        let entry = entries[index]
        activeTitle = (entry.name as NSString).deletingPathExtension
        startAudio(item: SMBStreamLoader.makePlayerItem(client: client, remotePath: entry.path))
    }

    private func startAudio(item: AVPlayerItem) {
        teardownAudioObserver()
        let p = AVPlayer(playerItem: item)
        player = p; isPlaying = true; p.play()
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak p] t in
            Task { @MainActor in
                audioTime = t.seconds.isFinite ? t.seconds : 0
                let d = p?.currentItem?.duration.seconds ?? 0
                audioDuration = d.isFinite ? d : 0
            }
        }
    }

    private func toggleAudioPlay() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
    }

    private func saveCurrentProgress() {
        guard let p = player else { return }
        let secs = p.currentTime().seconds
        guard secs.isFinite, secs > 1 else { return }
        switch source {
        case .web(let item, let d):
            guard let url = activePageURL else { return }
            ReadingHistory.recordProgress(in: context, title: item.title, url: url.absoluteString, fileType: .video, progress: secs, definitionID: d)
        case .nasVideo(let entries, _, _, let configID):
            guard let configID, entries.indices.contains(nasIndex), let duration = p.currentItem?.duration.seconds,
                  duration.isFinite, duration > 0 else { return }
            let entry = entries[nasIndex]
            ReadingHistory.recordProgress(in: context, title: entry.name, filePath: entry.path, fileType: .video,
                                          progress: min(secs / duration, 1), nasConfigID: configID)
        case .localVideo(let url, let history):
            let dur = p.currentItem?.duration.seconds ?? 0
            guard dur.isFinite, dur > 0 else { return }
            ReadingHistory.recordProgress(in: context, historyItem: history, title: url.deletingPathExtension().lastPathComponent,
                                          filePath: url.path, fileType: .video, progress: min(max(secs / dur, 0), 1))
        default: break
        }
    }

    private func teardownNASPlayer() {
        player?.stopAndDetach()
        player = nil
        if let file = tempFile { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()); tempFile = nil }
    }

    private func teardownAudioObserver() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    private func closePlayback() {
        cleanup()
        dismiss()
    }

    private func cleanup() {
        guard hasStarted else { return }
        hasStarted = false
        player?.pause()
        loadTask?.cancel(); session.cancel()
        saveCurrentProgress(); teardownAudioObserver(); teardownNASPlayer()
    }

    private func formatTime(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

@MainActor
extension AVPlayer {
    func stopAndDetach() {
        pause()
        SMBStreamLoader.cancel(in: currentItem?.asset)
        replaceCurrentItem(with: nil)
    }

    func pauseForDismissal() -> (@MainActor () -> Void)? {
        let wasPlaying = rate > 0
        pause()
        guard wasPlaying, let item = currentItem else { return nil }
        return { [weak self, weak item] in
            guard let self, let item, self.currentItem === item else { return }
            self.play()
        }
    }
}

// Unlike onDisappear, this lifetime ends only when the playback page is removed,
// not when AVKit presents fullscreen or a retry replaces AVPlayerSurface.
private struct PlayerLifetime: UIViewControllerRepresentable {
    let player: AVPlayer?
    let onDismantle: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDismantle: onDismantle) }
    func makeUIViewController(context: Context) -> LifetimeController {
        let controller = LifetimeController()
        controller.player = player
        return controller
    }
    func updateUIViewController(_ controller: LifetimeController, context: Context) {
        controller.player = player
        context.coordinator.onDismantle = onDismantle
    }
    static func dismantleUIViewController(_ controller: LifetimeController, coordinator: Coordinator) {
        let cleanup = coordinator.onDismantle
        Task { @MainActor in cleanup() }
    }

    // Pause at the beginning of an interactive navigation dismissal as well.
    // Presenting AVKit fullscreen or an inspector must keep the player alive.
    final class LifetimeController: UIViewController {
        weak var player: AVPlayer?

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            var ancestor: UIViewController? = self
            while let current = ancestor {
                if current.isMovingFromParent || current.isBeingDismissed {
                    if let resume = player?.pauseForDismissal() {
                        transitionCoordinator?.animate(alongsideTransition: nil) { transition in
                            if transition.isCancelled { resume() }
                        }
                    }
                    break
                }
                ancestor = current.parent
            }
        }
    }

    @MainActor
    final class Coordinator {
        var onDismantle: @MainActor () -> Void
        init(onDismantle: @escaping @MainActor () -> Void) { self.onDismantle = onDismantle }
    }
}

// MARK: - AVPlayerViewController Wrapper

private struct AVPlayerSurface: UIViewControllerRepresentable {
    @Binding var player: AVPlayer?
    let onEnded: (@MainActor () -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onEnded: onEnded) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.videoGravity = .resizeAspect
        vc.allowsPictureInPicturePlayback = true
        context.coordinator.sync(player: player)
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
        context.coordinator.onEnded = onEnded
        context.coordinator.sync(player: player)
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause(); vc.player = nil; coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        var onEnded: (@MainActor () -> Void)?
        private weak var item: AVPlayerItem?
        init(onEnded: (@MainActor () -> Void)?) { self.onEnded = onEnded }

        func sync(player: AVPlayer?) {
            let current = onEnded != nil ? player?.currentItem : nil
            guard current !== item else { return }
            stop()
            item = current
            if let current {
                NotificationCenter.default.addObserver(self, selector: #selector(ended), name: AVPlayerItem.didPlayToEndTimeNotification, object: current)
            }
        }
        func stop() { NotificationCenter.default.removeObserver(self); item = nil }
        @objc private func ended() { onEnded?() }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
