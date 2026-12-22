import CoveKit
import SwiftUI

struct TrashView: View {
    let account: ActiveAccount
    @State private var model: FolderModel
    @State private var purging: RemoteFile?
    @State private var isConfirmingEmpty = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 刚删的在上面。
    private static let order = FileOrder(key: .updatedAt, ascending: false)

    init(account: ActiveAccount) {
        self.account = account
        _model = State(initialValue: FolderModel(uri: .trash, client: account.client, order: Self.order))
    }

    var body: some View {
        let files = actions.visible(model.files)
        List {
            if let problem = model.problem, model.hasLoaded {
                RetryRow(problem: problem) { await model.reload() }
            }
            Section {
                ForEach(files) { file in
                    row(file).task(id: model.revision) {
                        if file.id == files.last?.id { await model.loadMore() }
                    }
                }
            } footer: {
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .animation(Motion.standard(reduceMotion), value: files.map(\.id))
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay {
            FolderPlaceholder(
                model: model, isEmpty: files.isEmpty,
                emptyTitle: "回收站是空的", emptyImage: "trash", emptyHint: "删除的文件会先放在这里。"
            )
        }
        .navigationTitle("回收站")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if actions.isEmptyingTrash {
                    ProgressView().accessibilityLabel("正在清空回收站")
                } else {
                    Button("清空") { isConfirmingEmpty = true }
                        .disabled(files.isEmpty)
                        .confirmationDialog("清空后，回收站里的文件都找不回来。", isPresented: $isConfirmingEmpty, titleVisibility: .visible) {
                            Button("清空回收站", role: .destructive) { actions.emptyTrash() }
                        }
                }
            }
        }
        .alert(
            "彻底删除“\(purging?.name ?? "")”？",
            isPresented: Binding { purging != nil } set: { if !$0 { purging = nil } }, presenting: purging
        ) { file in
            Button("取消", role: .cancel) {}
            Button("彻底删除", role: .destructive) { actions.purge([file]) }
        } message: { _ in
            Text("删除后找不回来。")
        }
        .hidesTabBarWithTransition()
        .onAppear { actions.track(model) }
        .task(id: FolderLoad(order: Self.order, revision: actions.revision)) {
            // 还在等撤销的先真的删掉，这里才看得到。
            await actions.settle()
            await model.load(by: Self.order)
        }
    }

    private var actions: FileActions { account.actions }

    private func row(_ file: RemoteFile) -> some View {
        FileRow(file: file, note: note(file))
            .contextMenu {
                restoreButton(file)
                Divider()
                purgeButton(file)
            }
            .swipeActions(edge: .leading) { restoreButton(file).tint(.green) }
            // 要先确认，所以不让一划到底，也不用会让行先消失的 destructive。
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("彻底删除", systemImage: "trash") { purging = file }.tint(.red)
            }
    }

    private func restoreButton(_ file: RemoteFile) -> some View {
        Button("恢复", systemImage: "arrow.uturn.backward") { actions.restore([file]) }
    }

    private func purgeButton(_ file: RemoteFile) -> some View {
        Button("彻底删除", systemImage: "trash", role: .destructive) { purging = file }
    }

    private func note(_ file: RemoteFile) -> String {
        var parts: [String] = []
        if let folder = file.originalURI?.parent {
            parts.append(folder.path.isEmpty ? "原来在“文件”" : "原来在“\(folder.path.joined(separator: "/"))”")
        }
        if let date = file.expiresAt {
            parts.append(date > .now ? "\(date.formatted(.relative(presentation: .numeric)))清除" : "即将清除")
        }
        return parts.joined(separator: " · ")
    }
}
