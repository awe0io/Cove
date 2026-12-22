import CoveKit
import SwiftUI

/// 问一个名字：新建文件夹、重命名共用。
struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let action: String
    let initial: String
    let submit: (String) -> Void
}

struct NameAlert: ViewModifier {
    @Binding var prompt: NamePrompt?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt?.id) { if let prompt { name = prompt.initial } }
            .alert(
                prompt?.title ?? "", isPresented: Binding { prompt != nil } set: { if !$0 { prompt = nil } }, presenting: prompt
            ) { prompt in
                TextField("名称", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {}
                Button(prompt.action) { prompt.submit(trimmed) }
                    .disabled(FileName.problem(in: trimmed) != nil || trimmed == prompt.initial)
            } message: { _ in
                if let hint { Text(hint) }
            }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hint: String? {
        switch FileName.problem(in: trimmed) {
        case .illegalCharacter(let character): "名字里不能有“\(character)”"
        case .tooLong: "名字太长了"
        case .reserved: "这个名字不能用"
        case .empty, nil: nil
        }
    }
}
