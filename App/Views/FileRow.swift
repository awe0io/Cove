import CoveKit
import SwiftUI

struct FileRow: View {
    let file: RemoteFile
    /// 改名还没得到服务器确认时，先显示新名字。
    var name: String?
    /// 不写就是“3 小时前 · 2.4 MB”。
    var note: String?

    var body: some View {
        HStack(spacing: 12) {
            FileIcon(file: file)
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? file.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if let note { return note }
        let time = file.updatedAt.formatted(.relative(presentation: .named))
        if file.isUploading { return "正在上传" }
        return file.isFolder ? time : "\(time) · \(file.size.formatted(.byteCount(style: .file)))"
    }
}

extension EnvironmentValues {
    @Entry var fileCache: FileCache?
}

/// 图片和视频显示缩略图，别的按类型给图标。
struct FileIcon: View {
    let file: RemoteFile
    @Environment(\.fileCache) private var cache
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack {
            if let thumbnail = thumbnail ?? cache?.readyThumbnail(of: file) {
                Image(uiImage: thumbnail).resizable().scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .overlay {
                        if file.fileKind == .video {
                            Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2)
                        }
                    }
            } else {
                Image(systemName: file.isFolder ? "folder.fill" : file.fileKind.image)
                    .font(.title2)
                    .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
        // 滑走时任务会取消，不再占着名额。
        .task(id: file.primaryEntity) { thumbnail = await cache?.thumbnail(of: file) }
    }
}

extension FileKind {
    var image: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .document: "doc.text"
        case .spreadsheet: "tablecells"
        case .presentation: "rectangle.on.rectangle"
        case .archive: "doc.zipper"
        case .other: "doc"
        }
    }
}

/// 正在建的文件夹：先占一行，建好了换成真的。
struct NewFolderRow: View {
    let folder: FileActions.NewFolder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(.secondary).frame(width: 40)
                .accessibilityHidden(true)
            Text(folder.uri.name ?? "").lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            ProgressView()
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在新建文件夹 \(folder.uri.name ?? "")")
    }
}

/// 列表顶上的一行：连不上时留着已有的内容，点它重试。
struct RetryRow: View {
    let problem: String
    let retry: () async -> Void

    var body: some View {
        Button { Task { await retry() } } label: {
            HStack {
                Text(problem).foregroundStyle(.red)
                Spacer()
                Text("重试").foregroundStyle(Color.accentColor)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 列表还没有东西可显示时的样子：正在取、取不到、本来就是空的。
struct FolderPlaceholder: View {
    let model: FolderModel
    let isEmpty: Bool
    let emptyTitle: String
    let emptyImage: String
    let emptyHint: String

    var body: some View {
        if !model.hasLoaded, let problem = model.problem {
            ContentUnavailableView {
                Label(problem, systemImage: "wifi.exclamationmark")
            } description: {
                Text("检查一下网络，或者确认服务器开着。")
            } actions: {
                Button("重试") { Task { await model.reload() } }.buttonStyle(.glass).controlSize(.small)
            }
        } else if !model.hasLoaded {
            ProgressView()
        } else if isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: emptyImage, description: Text(emptyHint))
        }
    }
}

/// 列表按什么取：换了排序、有改动生效，都要重新取。
struct FolderLoad: Hashable {
    let order: FileOrder
    let revision: Int
}
