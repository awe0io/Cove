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
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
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

    private var icon: String {
        if file.isFolder { return "folder.fill" }
        return switch (file.name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff", "svg", "raw", "dng": "photo"
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "ts", "flv": "film"
        case "mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "ape": "music.note"
        case "zip", "rar", "7z", "tar", "gz", "xz", "bz2", "zst": "doc.zipper"
        case "pdf", "doc", "docx", "txt", "md", "pages", "rtf": "doc.text"
        case "xls", "xlsx", "csv", "numbers": "tablecells"
        case "ppt", "pptx", "key": "rectangle.on.rectangle"
        default: "doc"
        }
    }
}

/// 正在建的文件夹：先占一行，建好了换成真的。
struct NewFolderRow: View {
    let folder: FileActions.NewFolder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(.secondary).frame(width: 32)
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
