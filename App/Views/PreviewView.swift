import AVFoundation
import CoveKit
import SwiftUI

/// 点开时那个文件夹里能看的文件，和从哪个开始。
struct FilePreview: Identifiable {
    let id = UUID()
    let files: [RemoteFile]
    let startID: String
}

/// 全屏预览，左右滑看同一个文件夹里的其他文件。图片往下拖关闭、点一下收起按钮；
/// 文档和视频自己要用上下拖动，所以留一个关闭按钮。
struct PreviewView: View {
    let preview: FilePreview
    let account: ActiveAccount

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: String?
    @State private var hidesChrome = false
    @State private var info: RemoteFile?
    /// 正在为分享、存相册准备文件。
    @State private var job: Task<Void, Never>?
    @State private var jobProgress: Progress?

    init(preview: FilePreview, account: ActiveAccount) {
        self.preview = preview
        self.account = account
        _current = State(initialValue: preview.startID)
    }

    private var file: RemoteFile? { preview.files.first { $0.id == current } }
    /// 只有图片能把按钮收起来，别的页一直显示。
    private var showsChrome: Bool { !hidesChrome || file?.fileKind != .image }

    var body: some View {
        GeometryReader { proxy in
            pager(insets: EdgeInsets(
                top: proxy.safeAreaInsets.top + 60, leading: 0, bottom: proxy.safeAreaInsets.bottom + 68, trailing: 0
            ))
            .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) { if showsChrome { topBar.transition(.opacity) } }
        .overlay(alignment: .bottom) { if showsChrome { bottomBar.transition(.opacity) } }
        .animation(Motion.standard(reduceMotion), value: showsChrome)
        .modifier(NoticeOverlay(actions: account.actions))
        .statusBarHidden(!showsChrome)
        .sheet(item: $info) { FileInfoView(file: $0) }
        .accessibilityAction(.escape) { dismiss() }
        .onChange(of: current) { cancelJob() }
        .onDisappear { cancelJob() }
    }

    private func pager(insets: EdgeInsets) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(preview.files) { file in
                    PreviewPage(
                        file: file, account: account, insets: insets, isCurrent: file.id == current, isStart: file.id == preview.startID,
                        onTap: { hidesChrome.toggle() }, onDismiss: { dismiss() },
                        onNeedsChrome: { hidesChrome = false }, onOpenElsewhere: { share(file) }
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(file.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
    }

    // MARK: 按钮

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("关闭", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            Text(file?.name ?? "")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)
                .frame(maxWidth: .infinity)
            // 和左边的按钮一样宽，标题才在正中。
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 16)
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            if job != nil {
                if let jobProgress { ProgressView(jobProgress).labelsHidden().frame(width: 160) } else { ProgressView() }
                barButton("取消", "xmark", action: cancelJob)
            } else if let file {
                barButton("发送文件", "square.and.arrow.up") { share(file) }
                if file.fileKind == .image || file.fileKind == .video {
                    barButton("存到相册", "square.and.arrow.down") { saveToPhotos(file) }
                }
                barButton("信息", "info.circle") { info = file }
                if file.canTrash {
                    barButton("删除", "trash") {
                        // 回到列表，撤销条在那里。
                        account.actions.delete([file])
                        dismiss()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.bottom, 8)
    }

    private func barButton(_ title: String, _ image: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: image, action: action)
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(width: 52, height: 44)
            .contentShape(.rect)
            .buttonStyle(.plain)
    }

    // MARK: 拿到文件再做的事

    private func share(_ file: RemoteFile) {
        withContent(of: file) { url in
            // 等按钮回弹做完再弹：系统分享面板弹出时主线程会停一下（Beam 上逐帧量过）。
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let presenter = UIApplication.shared.topViewController else { return }
            let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            controller.popoverPresentationController?.sourceView = presenter.view
            presenter.present(controller, animated: true)
        }
    }

    private func saveToPhotos(_ file: RemoteFile) {
        withContent(of: file) { url in
            do {
                try await PhotoSaver.save(url, isVideo: file.fileKind == .video)
                account.actions.notice = .init(text: "已存到相册", isSuccess: true)
            } catch PhotoSaver.Failure.denied {
                account.actions.notice = .init(text: "没有存照片的权限，请到系统设置里打开")
            } catch {
                account.actions.notice = .init(text: "没存进相册，相册可能不支持这种格式")
            }
        }
    }

    private func withContent(of file: RemoteFile, _ use: @escaping @MainActor (URL) async -> Void) {
        guard job == nil else { return }
        jobProgress = nil
        job = Task {
            do {
                let url = try await account.files.content(of: file) { jobProgress = $0 }
                if !Task.isCancelled { await use(url) }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    account.actions.notice = .init(text: (error as? CloudreveError ?? .unreachable).userMessage)
                }
            }
            // 被取消的那次不要动后来新开的。
            if !Task.isCancelled { job = nil }
        }
    }

    private func cancelJob() {
        job?.cancel()
        job = nil
    }
}

extension UIApplication {
    var topViewController: UIViewController? {
        var top = connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
