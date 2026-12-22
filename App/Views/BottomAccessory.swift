import CoveKit
import SwiftUI

/// 底栏上方那一条。同一时间只出现一样：撤销条 > 多选工具栏 > 传输进度（docs/DESIGN.md）。
struct BottomAccessory: ViewModifier {
    let actions: FileActions
    let uploads: UploadCenter
    @State private var isShowingTransfers = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isShown: Bool { actions.deletion != nil || actions.selection != nil || uploads.hasNews }

    func body(content: Content) -> some View {
        placed(content)
            .sensoryFeedback(.success, trigger: actions.deletion?.id) { _, new in new != nil }
            .sensoryFeedback(.success, trigger: uploads.justFinished) { _, new in new }
            .sheet(isPresented: $isShowingTransfers) {
                NavigationStack { TransfersView(uploads: uploads) }
            }
    }

    @ViewBuilder private func placed(_ content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isShown) { bar }
        } else {
            // 26.0 的附件不能按条件收起，会留一条空的，所以自己浮一条在底栏上面。
            content.overlay(alignment: .bottom) {
                if isShown {
                    bar
                        .frame(height: 48)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 60)
                        .transition(.opacity)
                }
            }
            .animation(Motion.standard(reduceMotion), value: isShown)
        }
    }

    @ViewBuilder private var bar: some View {
        if let deletion = actions.deletion {
            UndoBar(deletion: deletion) { actions.undoDeletion() }
        } else if let selection = actions.selection {
            SelectionBar(selection: selection, actions: actions)
        } else {
            Button { isShowingTransfers = true } label: { TransferBar(uploads: uploads) }.buttonStyle(.plain)
        }
    }
}

private struct UndoBar: View {
    let deletion: FileActions.Deletion
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(.subheadline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button("撤销", action: undo)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .task(id: deletion.id) { AccessibilityNotification.Announcement("\(message)，可以撤销").post() }
    }

    private var message: String {
        deletion.files.count == 1 ? "已删除“\(deletion.files[0].name)”" : "已删除 \(deletion.files.count) 项"
    }
}

private struct SelectionBar: View {
    let selection: FileSelection
    let actions: FileActions

    var body: some View {
        let files = selection.files
        HStack(spacing: 0) {
            button("移动", "folder", enabled: files.allSatisfy { $0.can(.lockFile) }) {
                actions.destinationRequest = .init(files: files, isCopying: false)
            }
            button("复制到", "doc.on.doc", enabled: files.allSatisfy { $0.can(.lockFile) }) {
                actions.destinationRequest = .init(files: files, isCopying: true)
            }
            button("分享", "link", enabled: files.allSatisfy { $0.can(.share) }) { actions.shareRequest = .init(files: files) }
            button("删除", "trash", enabled: files.allSatisfy(\.canTrash)) {
                actions.selection = nil
                actions.delete(files)
            }
            .tint(.red)
        }
        .disabled(files.isEmpty)
        .padding(.horizontal, 8)
    }

    private func button(_ title: String, _ image: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // 四个并排，图标在上、字在下才放得开。
            VStack(spacing: 2) {
                Image(systemName: image).font(.body).frame(height: 20)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1)
            }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
    }
}

/// 顶上的提示（没成是红字，成了是绿字），约 5 秒后消失，点一下也能关掉。
struct NoticeOverlay: ViewModifier {
    let actions: FileActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let notice = actions.notice {
                    Button { actions.notice = nil } label: {
                        Text(notice.text)
                            .font(.subheadline)
                            .foregroundStyle(notice.isSuccess ? Color.green : Color.red)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
                    .padding(.horizontal, 16)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    .task(id: notice.id) {
                        AccessibilityNotification.Announcement(notice.text).post()
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled, actions.notice?.id == notice.id { actions.notice = nil }
                    }
                }
            }
            .animation(Motion.standard(reduceMotion), value: actions.notice)
            .sensoryFeedback(trigger: actions.notice) { _, new in new.map { $0.isSuccess ? SensoryFeedback.success : SensoryFeedback.error } }
    }
}
