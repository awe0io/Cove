import CoveKit
import SwiftUI

/// 移动、复制时挑一个文件夹。往下拉就是取消。
struct DestinationPicker: View {
    let request: FileActions.DestinationRequest
    let account: ActiveAccount

    var body: some View {
        NavigationStack {
            DestinationFolder(uri: .my, title: "文件", request: request, account: account)
                .navigationDestination(for: CloudreveURI.self) { uri in
                    DestinationFolder(uri: uri, title: uri.name ?? "文件", request: request, account: account)
                }
        }
        .modifier(NoticeOverlay(actions: account.actions))
    }
}

private struct DestinationFolder: View {
    let title: String
    let request: FileActions.DestinationRequest
    let account: ActiveAccount
    @State private var model: FolderModel
    @State private var namePrompt: NamePrompt?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(uri: CloudreveURI, title: String, request: FileActions.DestinationRequest, account: ActiveAccount) {
        self.title = title
        self.request = request
        self.account = account
        _model = State(initialValue: FolderModel(uri: uri, client: account.client, order: Self.order))
    }

    /// 服务器总把文件夹排在文件前面，取到第一个文件就说明文件夹都齐了。
    private static let order = FileOrder(key: .name, ascending: true)

    var body: some View {
        let folders = actions.visible(model.files).filter(\.isFolder)
        let creating = actions.newFolders(in: model.uri)
        List {
            if let problem = model.problem, model.hasLoaded {
                RetryRow(problem: problem) { await model.reload() }
            }
            Section {
                ForEach(creating) { NewFolderRow(folder: $0).selectionDisabled() }
                ForEach(folders) { folder in
                    NavigationLink(value: folder.uri) { FileRow(file: folder) }
                        // 文件夹不能放进它自己里面。
                        .disabled(request.files.contains { $0.id == folder.id } || !folder.can(.enterFolder))
                        .task(id: model.revision) {
                            if folder.id == folders.last?.id, model.files.last?.isFolder == true { await model.loadMore() }
                        }
                }
            } footer: {
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .animation(Motion.standard(reduceMotion), value: folders.map(\.id))
        .animation(Motion.standard(reduceMotion), value: creating.map(\.id))
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay {
            FolderPlaceholder(
                model: model, isEmpty: folders.isEmpty && creating.isEmpty,
                emptyTitle: "这里没有文件夹", emptyImage: "folder",
                emptyHint: request.isCopying ? "可以直接复制到这里。" : "可以直接移到这里。"
            )
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.folder?.can(.createFile) == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        namePrompt = NamePrompt(title: "新建文件夹", action: "创建", initial: "") {
                            actions.createFolder(named: $0, in: model.uri)
                        }
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(request.isCopying ? "复制到这里" : "移到这里", action: confirm)
                    .buttonStyle(.glassProminent)
                    .disabled(!canConfirm)
            }
        }
        .modifier(NameAlert(prompt: $namePrompt))
        .onAppear { actions.track(model) }
        .task(id: FolderLoad(order: Self.order, revision: actions.revision)) { await model.load(by: Self.order) }
    }

    private var actions: FileActions { account.actions }

    /// 本来就在这个文件夹里的不用移，复制过来也只会重名。
    private var canConfirm: Bool {
        model.folder?.can(.createFile) == true && !request.files.contains { $0.uri.parent == model.uri }
    }

    private func confirm() {
        if request.isCopying {
            actions.copy(request.files, to: model.uri)
        } else {
            actions.move(request.files, to: model.uri)
        }
        actions.selection = nil
        actions.destinationRequest = nil
    }
}
