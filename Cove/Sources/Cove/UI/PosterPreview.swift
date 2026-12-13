import SwiftUI

struct PosterPreview: View {
    let item: ParsedItem
    let definitionID: String?
    let siteName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ambient = true
    @State private var showPage = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ambient {
                CoveImage(url: item.thumbnail, referer: item.pageURL, definitionID: definitionID)
                    .blur(radius: 44)
                    .overlay(.black.opacity(0.55))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("poster.close")
                    Spacer()
                    Button(ambient ? "切换为黑色背景" : "使用海报背景",
                           systemImage: ambient ? "rectangle.inset.filled" : "rectangle.fill") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { ambient.toggle() }
                    }
                    .accessibilityIdentifier("poster.background")
                    Button("原始网页", systemImage: "safari") { showPage = true }
                        .accessibilityIdentifier("poster.page")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .tint(.white)
                .controlSize(.large)

                CoveImage(url: item.thumbnail, referer: item.pageURL, definitionID: definitionID, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 480, maxHeight: .infinity)
                    .accessibilityHidden(true)

                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        ItemTitleView(title: item.title, titleImage: item.titleImage, referer: item.pageURL,
                                      definitionID: definitionID, font: .title2.bold(), fontSize: 22,
                                      foregroundColor: .white)
                        let metadata = [item.extra, item.duration].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !metadata.isEmpty {
                            Text(metadata).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                    NavigationLink {
                        ResourceRouter(target: .webItem(item, kind: .video, definitionID: definitionID, siteName: siteName))
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("poster.play")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar, .tabBar)
        .navigationBarBackButtonHidden()
        .sheet(isPresented: $showPage) {
            NavigationStack {
                WebBrowserView(url: item.pageURL)
                    .navigationTitle("原始网页")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { showPage = false } }
            }
        }
    }
}
