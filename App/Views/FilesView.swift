import CoveKit
import PhotosUI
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
    let account: ActiveAccount
    @State private var model: FolderModel
    @State private var sheets = FileSheets()
    @State private var isShowingTrash = false
    @State private var isSearching = false
    @State private var searchText = ""
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var photos: [PhotosPickerItem] = []
    @AppStorage("fileOrderKey") private var orderKey = FileOrder.Key.name
    @AppStorage("fileOrderAscending") private var ascending = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(uri: CloudreveURI, title: String, account: ActiveAccount) {
        self.title = title
        self.account = account
        _model = State(initialValue: FolderModel(
            uri: uri, client: account.client, order: FileOrder(key: .name, ascending: true)
        ))
    }

    var body: some View {
        let files = actions.visible(model.files).filter { !account.uploads.isOwnPlaceholder($0) }
        let uploading = account.uploads.unfinished(in: model.uri)
        let creating = actions.newFolders(in: model.uri)
        List(selection: selectedIDs) {
            if let problem = model.problem, model.hasLoaded {
                RetryRow(problem: problem) { await model.reload() }.selectionDisabled()
            }
            Section {
                ForEach(creating) { NewFolderRow(folder: $0).selectionDisabled() }
                ForEach(uploading) { UploadRow(item: $0, uploads: account.uploads).selectionDisabled() }
                ForEach(files) { file in
                    FileItem(file: file, siblings: files, account: account, sheets: sheets, isSelecting: selection != nil)
                        .task(id: model.revision) {
                            if file.id == files.last?.id { await model.loadMore() }
                        }
                }
            } footer: {
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .environment(\.editMode, .constant(selection == nil ? .inactive : .active))
        .animation(Motion.standard(reduceMotion), value: files.map(\.id))
        .animation(Motion.standard(reduceMotion), value: creating.map(\.id))
        .animation(Motion.standard(reduceMotion), value: uploading.map(\.id))
        .animation(Motion.standard(reduceMotion), value: selection == nil)
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay {
            FolderPlaceholder(
                model: model, isEmpty: files.isEmpty && creating.isEmpty && uploading.isEmpty,
                emptyTitle: "这里还没有文件", emptyImage: "folder", emptyHint: canUpload ? "点右上角的加号上传。" : "别人放进来的文件会显示在这里。"
            )
        }
        .navigationTitle(selection.map { $0.ids.isEmpty ? "选择项目" : "已选 \($0.ids.count) 项" } ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(selection != nil)
        .toolbar { toolbar(files) }
        // 盖在上面，不是换掉，取消搜索后列表还停在原来的位置。
        .accessibilityHidden(isSearching)
        .overlay { if isSearching { SearchResults(folder: model.uri, text: searchText, account: account, sheets: sheets) } }
        .searchable(
            text: $searchText, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: model.uri.name.map { "在“\($0)”里搜索" } ?? "搜索"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onChange(of: isSearching) { if isSearching, selection != nil { actions.selection = nil } }
        .modifier(FileSheetsHost(sheets: sheets, account: account))
        .photosPicker(
            isPresented: $isPickingPhotos, selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
        )
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            account.uploads.add(photos, to: model.uri)
            photos = []
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if let urls = try? result.get() { account.uploads.add(urls, to: model.uri) }
        }
        .navigationDestination(isPresented: $isShowingTrash) { TrashView(account: account) }
        .onAppear { actions.track(model) }
        .onDisappear { if selection != nil { actions.selection = nil } }
        .task {
            await model.keepFresh { UIApplication.shared.applicationState == .active }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.hasLoaded { Task { await model.reload() } }
        }
        // 第一次进来、返回这一页、换排序、有改动生效时都从这里取。
        .task(id: FolderLoad(order: order, revision: actions.revision)) { await model.load(by: order) }
    }

    private var actions: FileActions { account.actions }
    private var canUpload: Bool { model.folder?.can(.uploadFile) == true }
    private var canCreateFolder: Bool { model.folder?.can(.createFile) == true }
    private var order: FileOrder { FileOrder(key: orderKey, ascending: ascending) }

    /// 只认自己这一页的多选。
    private var selection: FileSelection? {
        actions.selection.flatMap { $0.folder === model ? $0 : nil }
    }

    private var selectedIDs: Binding<Set<String>> {
        Binding { selection?.ids ?? [] } set: { selection?.ids = $0 }
    }

    // MARK: 顶栏

    @ToolbarContentBuilder private func toolbar(_ files: [RemoteFile]) -> some ToolbarContent {
        if let selection {
            let all = Set(files.filter(actions.canAct).map(\.id))
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.ids == all ? "取消全选" : "全选") {
                    selection.ids = selection.ids == all ? [] : all
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成", systemImage: "checkmark") { actions.selection = nil }
            }
        } else {
            if canUpload || canCreateFolder {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("添加", systemImage: "plus") {
                        if canUpload {
                            Button("上传照片和视频", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
                            Button("上传文件", systemImage: "doc") { isPickingFiles = true }
                        }
                        if canCreateFolder {
                            Button("新建文件夹", systemImage: "folder.badge.plus") {
                                sheets.namePrompt = NamePrompt(title: "新建文件夹", action: "创建", initial: "") {
                                    actions.createFolder(named: $0, in: model.uri)
                                }
                            }
                        }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("更多", systemImage: "ellipsis") {
                    Button("选择", systemImage: "checkmark.circle") { actions.selection = FileSelection(folder: model) }
                        .disabled(files.isEmpty)
                    Picker("排序方式", systemImage: "arrow.up.arrow.down", selection: $orderKey) {
                        ForEach(FileOrder.Key.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("顺序", selection: $ascending) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                    Divider()
                    Button("回收站", systemImage: "trash") { isShowingTrash = true }
                }
            }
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
