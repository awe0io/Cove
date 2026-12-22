import CoveKit
import SwiftUI

/// 文件列表和搜索结果共用的弹窗。放在页面上而不是行里，行没了弹窗也不会跟着关。
@MainActor @Observable final class FileSheets {
    var namePrompt: NamePrompt?
    var preview: FilePreview?
    var info: RemoteFile?
}

struct FileSheetsHost: ViewModifier {
    @Bindable var sheets: FileSheets
    let account: ActiveAccount

    func body(content: Content) -> some View {
        content
            .modifier(NameAlert(prompt: $sheets.namePrompt))
            .fullScreenCover(item: $sheets.preview) { PreviewView(preview: $0, account: account) }
            .sheet(item: $sheets.info) { FileInfoView(file: $0) }
    }
}

/// 一个文件或文件夹：点开、长按菜单、左右滑。
struct FileItem: View {
    let file: RemoteFile
    /// 同一张表里的其他文件，预览时左右滑着看。
    let siblings: [RemoteFile]
    /// 不写就是时间和大小。
    var note: String?
    let account: ActiveAccount
    let sheets: FileSheets
    var isSelecting = false

    private var actions: FileActions { account.actions }

    var body: some View {
        let newName = actions.newNames[file.id]
        let row = FileRow(file: file, name: newName, note: note)
        Group {
            if file.isFolder {
                NavigationLink(value: file.uri) { row }
            } else if !isSelecting, !file.isUploading {
                Button(action: open) { row.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                    .foregroundStyle(.primary)
            } else {
                row
            }
        }
        // 正在改名的文件夹地址马上要变，先别进去。
        .disabled(newName != nil)
        .selectionDisabled(!actions.canAct(on: file))
        .contextMenu {
            if !isSelecting, actions.canAct(on: file) { menu }
        }
        .swipeActions(edge: .leading) {
            if file.can(.share), actions.canAct(on: file) {
                Button("分享链接", systemImage: "link", action: share).tint(.blue)
            }
        }
        .swipeActions(edge: .trailing) {
            if file.canTrash, actions.canAct(on: file) {
                Button("删除", systemImage: "trash", role: .destructive) { actions.delete([file]) }
            }
        }
    }

    private func open() {
        sheets.preview = FilePreview(files: siblings.filter { !$0.isFolder && actions.canAct(on: $0) }, startID: file.id)
    }

    private func share() { actions.shareRequest = .init(files: [file]) }

    @ViewBuilder private var menu: some View {
        if file.can(.share) { Button("分享链接", systemImage: "link", action: share) }
        if file.can(.renameFile) {
            Button("重命名", systemImage: "pencil") {
                sheets.namePrompt = NamePrompt(title: "重命名", action: "完成", initial: file.name) { actions.rename(file, to: $0) }
            }
        }
        if file.can(.lockFile) {
            Button("移动", systemImage: "folder") {
                actions.destinationRequest = .init(files: [file], isCopying: false)
            }
            Button("复制到", systemImage: "doc.on.doc") {
                actions.destinationRequest = .init(files: [file], isCopying: true)
            }
        }
        Button("信息", systemImage: "info.circle") { sheets.info = file }
        if file.canTrash {
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { actions.delete([file]) }
        }
    }
}

extension RemoteFile {
    /// 能不能移进回收站。
    var canTrash: Bool { !isUploading && can(.deleteFile) && can(.softDelete) }
}
