import CoveKit
import SwiftUI

struct FilesView: View {
    let account: ActiveAccount

    var body: some View {
        NavigationStack {
            FolderView(uri: .my, title: "文件", account: account)
                .navigationDestination(for: CloudreveURI.self) { uri in
                    FolderView(uri: uri, title: uri.name ?? "文件", account: account)
                }
        }
    }
}

/// 一个文件夹。子文件夹里底栏一直在（和系统“文件”App 一样），上传进度才看得见。
private struct FolderView: View {
    let title: String
    @State private var model: FolderModel
    @AppStorage("fileOrderKey") private var orderKey = FileOrder.Key.name
    @AppStorage("fileOrderAscending") private var ascending = true
    @Environment(\.scenePhase) private var scenePhase

    init(uri: CloudreveURI, title: String, account: ActiveAccount) {
        self.title = title
        _model = State(initialValue: FolderModel(
            uri: uri, client: account.client, order: FileOrder(key: .name, ascending: true)
        ))
    }

    var body: some View {
        List {
            if let problem = model.problem, model.hasLoaded { retryRow(problem) }
            Section {
                ForEach(model.files) { file in
                    row(file).task { await model.loadMore(after: file) }
                }
            } footer: {
                if model.isLoading, model.hasLoaded { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay { placeholder }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { sortMenu } }
        .task {
            model.order = FileOrder(key: orderKey, ascending: ascending)
            await model.reload()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.hasLoaded { Task { await model.reload() } }
        }
        .onChange(of: orderKey) { model.order = FileOrder(key: orderKey, ascending: ascending) }
        .onChange(of: ascending) { model.order = FileOrder(key: orderKey, ascending: ascending) }
    }

    @ViewBuilder private func row(_ file: RemoteFile) -> some View {
        if file.isFolder {
            NavigationLink(value: file.uri) { FileRow(file: file) }
        } else {
            FileRow(file: file)
        }
    }

    private func retryRow(_ problem: String) -> some View {
        Button { Task { await model.reload() } } label: {
            HStack {
                Text(problem).foregroundStyle(.red)
                Spacer()
                Text("重试").foregroundStyle(Color.accentColor)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var placeholder: some View {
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
        } else if model.files.isEmpty {
            ContentUnavailableView("这里还没有文件", systemImage: "folder", description: Text("在网页上传后，这里会显示出来。"))
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序方式", selection: $orderKey) {
                ForEach(FileOrder.Key.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("顺序", selection: $ascending) {
                Text("升序").tag(true)
                Text("降序").tag(false)
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
    }
}

private extension FileOrder.Key {
    var title: String {
        switch self {
        case .name: "名称"
        case .size: "大小"
        case .updatedAt: "修改时间"
        case .createdAt: "创建时间"
        }
    }
}

private struct FileRow: View {
    let file: RemoteFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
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
