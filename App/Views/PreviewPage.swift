import AVKit
import CoveKit
import QuickLook
import SwiftUI

/// 预览里的一页。滑到了才取内容，滑走就放掉。
struct PreviewPage: View {
    let file: RemoteFile
    let account: ActiveAccount
    /// 除了图片，内容都让开上下的按钮。
    let insets: EdgeInsets
    let isCurrent: Bool
    let isStart: Bool
    let onTap: () -> Void
    let onDismiss: () -> Void
    /// 这一页自己关不掉（动图、出错），得把按钮放出来。
    let onNeedsChrome: () -> Void
    let onOpenElsewhere: () -> Void

    private enum Phase {
        case loading, image(UIImage), document(URL), media(AVPlayer, AVPlayerItem)
        /// 太大了，问过再下。
        case large
        /// 这里打不开，可以交给别的 App。
        case unsupported
        case failed(String)
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var phase = Phase.loading
    @State private var progress: Progress?
    @State private var placeholder: UIImage?
    @State private var attempt = 0
    @State private var allowsLarge = false

    /// 超过这么大的不自动下，免得滑一下就跑掉几百兆流量。
    private static let automaticLimit: Int64 = 50_000_000

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { await load() }
        .onDisappear {
            if case .media(let player, _) = phase { player.pause() }
            // 大图一张就几十兆，滑走就放掉。
            phase = .loading
            progress = nil
        }
        .onChange(of: needsChrome) { if needsChrome { onNeedsChrome() } }
        .onChange(of: isCurrent) {
            if !isCurrent, case .media(let player, _) = phase { player.pause() }
        }
    }

    private var needsChrome: Bool {
        switch phase {
        case .image, .loading: false
        default: isCurrent
        }
    }

    private var isDark: Bool { file.fileKind == .image || file.fileKind == .video }
    private var background: Color { isDark ? .black : .coveBackground }

    @ViewBuilder private var content: some View {
        switch phase {
        case .image(let image):
            ZoomableImage(image: image, onTap: onTap, onDismiss: onDismiss).accessibilityLabel("图片 \(file.name)")
        case .document(let url):
            QuickLookView(url: url).padding(insets)
        case .media(let player, let item):
            PlayerView(player: player).padding(insets)
                .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                    if status == .failed { phase = .failed("播放不了，可能是网络断了，或者这种编码系统不支持") }
                }
        case .loading:
            loading.contentShape(.rect).onTapGesture(perform: onTap)
        case .large:
            message(size) { button("下载并查看") { allowsLarge = true; attempt += 1 } }
        case .unsupported:
            message("这里打不开这种文件（\(size)）") { button("用其他 App 打开", action: onOpenElsewhere) }
        case .failed(let problem):
            message(problem) {
                button("重试") { attempt += 1 }
                button("用其他 App 打开", action: onOpenElsewhere)
            }
        }
    }

    private var size: String { file.size.formatted(.byteCount(style: .file)) }

    private var loading: some View {
        ZStack {
            if let placeholder { Image(uiImage: placeholder).resizable().scaledToFit() }
            Group {
                if let progress { ProgressView(progress).labelsHidden().frame(width: 160) } else { ProgressView() }
            }
            .tint(isDark ? .white : nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ text: String, @ViewBuilder actions: () -> some View) -> some View {
        ContentUnavailableView {
            Label(file.name, systemImage: file.fileKind.image)
        } description: {
            Text(text)
        } actions: {
            actions()
        }
        .padding(insets)
        .environment(\.colorScheme, isDark ? .dark : colorScheme)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.glass).controlSize(.small)
    }

    // MARK: 取内容

    private func load() async {
        phase = .loading
        progress = nil
        do {
            switch file.fileKind {
            case .video, .audio: try await loadMedia()
            case .archive: phase = .unsupported
            default: try await loadDocument()
            }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            phase = .failed((error as? CloudreveError ?? .unreachable).userMessage)
        }
    }

    private func loadMedia() async throws {
        guard FileKind.isPlayable(name: file.name) else { return phase = .unsupported }
        // 下过的放本机那份，没有就边下边播。
        let url: URL
        if let local = account.files.localContent(of: file) { url = local } else { url = try await account.client.contentURL(of: file).url }
        guard !Task.isCancelled else { return }
        // 静音拨片开着也出声，切到后台音乐接着放。
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        phase = .media(player, item)
        if isStart, isCurrent, attempt == 0 { player.play() }
    }

    private func loadDocument() async throws {
        if file.fileKind == .image { placeholder = await account.files.thumbnail(of: file) }
        let url: URL
        if let local = account.files.localContent(of: file) {
            url = local
        } else {
            guard file.size <= Self.automaticLimit || allowsLarge else { return phase = .large }
            url = try await account.files.content(of: file) { progress = $0 }
        }
        if file.fileKind == .image {
            let image = await Task.detached(priority: .userInitiated) {
                ImageDecoder.isStill(url) ? ImageDecoder.decode(url, maxPixels: 4096) : nil
            }.value
            guard !Task.isCancelled else { return }
            if let image { return phase = .image(image) }
        }
        guard !Task.isCancelled else { return }
        phase = QLPreviewController.canPreview(url as NSURL) ? .document(url) : .unsupported
    }
}

private struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

/// 系统的快速查看，嵌在页里：PDF、Office、文本、动图。
private struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}
