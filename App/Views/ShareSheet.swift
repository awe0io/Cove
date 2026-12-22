import CoveKit
import SwiftUI

/// 给文件建分享链接。一条链接只能对应一个文件或文件夹，选了几个就建几条。往下拉关掉。
struct ShareSheet: View {
    let files: [RemoteFile]
    let account: ActiveAccount

    private struct Created: Identifiable {
        let file: RemoteFile
        let url: URL
        var id: String { file.id }
    }

    @State private var days: Int? = 7
    @State private var downloads: Int?
    @State private var usesPassword = false
    @State private var password = SharePassword.random()
    @State private var created: [Created] = []
    @State private var existing: [SharedLink] = []
    @State private var isCreating = false
    @State private var copiedAll = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            List {
                if !created.isEmpty {
                    Section {
                        ForEach(created) { LinkRow(name: $0.file.name, url: $0.url) }
                    } footer: {
                        if usesPassword { Text("密码 \(password) 已经带在链接里，打开就能看。") }
                    }
                }
                if !remaining.isEmpty {
                    options
                    Section {
                        OnboardingButton(title: created.isEmpty ? "创建链接" : "继续创建剩下的", isWorking: isCreating) { create() }
                            .disabled(isCreating || (usesPassword && !SharePassword.isValid(password)))
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                    }
                }
                if let file = files.first, !existing.isEmpty {
                    Section("之前创建的") {
                        ForEach(existing) { link in
                            NavigationLink {
                                SharedLinkView(link: link, source: file.uri, shares: account.shares)
                            } label: {
                                SharedLinkRow(link: link, showsName: false)
                            }
                        }
                    }
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle(files.count == 1 ? "分享“\(files[0].name)”" : "分享 \(files.count) 项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if created.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("全部拷贝", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = created.map { "\($0.file.name)\n\($0.url.absoluteString)" }.joined(separator: "\n\n")
                            copiedAll += 1
                        }
                        .symbolEffect(.bounce, value: copiedAll)
                    }
                }
            }
            // 从详情页回来时也重新取，那里可能改过、取消过。
            .onAppear { Task { await loadExisting() } }
        }
        .animation(Motion.standard(reduceMotion), value: created.count)
        .animation(Motion.standard(reduceMotion), value: usesPassword)
        .animation(Motion.standard(reduceMotion), value: existing.map(\.id))
        .sensoryFeedback(.success, trigger: remaining.isEmpty) { _, new in new }
        .sensoryFeedback(.success, trigger: copiedAll)
        .modifier(NoticeOverlay(actions: account.actions))
        .presentationDetents([.medium, .large])
    }

    private var remaining: [RemoteFile] {
        files.filter { file in !created.contains { $0.id == file.id } }
    }

    private var options: some View {
        Section {
            Picker("有效期", selection: $days) {
                ForEach(ShareChoice.days, id: \.self) { Text(ShareChoice.title(days: $0)).tag($0) }
            }
            Picker("下载次数", selection: $downloads) {
                ForEach(ShareChoice.downloads, id: \.self) { Text(ShareChoice.title(downloads: $0)).tag($0) }
            }
            Toggle("需要密码", isOn: $usesPassword)
            if usesPassword {
                LabeledContent("密码") {
                    TextField("字母和数字", text: $password)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                }
            }
        } footer: {
            if usesPassword, !password.isEmpty, !SharePassword.isValid(password) {
                Text("密码只能用英文字母和数字，最长 32 位。").foregroundStyle(.red)
            } else if usesPassword {
                Text("密码创建后不能改。")
            }
        }
        .disabled(isCreating || !created.isEmpty)
    }

    private func create() {
        isCreating = true
        let terms = ShareTerms(expires: ShareChoice.date(days: days), downloads: downloads)
        Task {
            // 一个没成就停下，已经建好的留着，可以接着建剩下的。
            for file in remaining {
                guard let url = await account.shares.create(for: file, password: usesPassword ? password : nil, terms: terms) else { break }
                created.append(Created(file: file, url: url))
            }
            isCreating = false
            // 多选着进来的，全建好了就收起多选。
            if remaining.isEmpty { account.actions.selection = nil }
        }
    }

    private func loadExisting() async {
        guard files.count == 1 else { return }
        let links = await account.shares.links(of: files[0])
        existing = links.filter { link in !created.contains { $0.url == link.url } }.sorted { $0.createdAt > $1.createdAt }
    }
}

/// 有效期和次数能选哪些。建和改共用。
enum ShareChoice {
    static let days: [Int?] = [1, 7, 30, nil]
    static let downloads: [Int?] = [nil, 1, 5, 10, 50]

    static func title(days: Int?) -> String { days.map { "\($0) 天" } ?? "永久" }
    static func title(downloads: Int?) -> String { downloads.map { "\($0) 次" } ?? "不限" }
    static func date(days: Int?) -> Date? { days.map { .now + Double($0) * 86_400 } }
}

/// 一条链接：名字、地址，行尾拷贝和系统分享。
struct LinkRow: View {
    var name: String?
    let url: URL
    @State private var copied = 0
    @State private var showsCheck = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let name { Text(name).lineLimit(1).truncationMode(.middle) }
                Text(url.absoluteString)
                    .font(name == nil ? .body : .footnote)
                    .foregroundStyle(name == nil ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                UIPasteboard.general.url = url
                copied += 1
            } label: {
                icon(showsCheck ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(showsCheck ? Color.green : Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(showsCheck ? "已拷贝" : "拷贝链接")
            ShareLink(item: url) { icon("square.and.arrow.up").foregroundStyle(Color.accentColor) }
                .accessibilityLabel("用其他 App 分享")
        }
        // 一行里有两个按钮，各点各的，不让整行一起响应。
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
        .sensoryFeedback(.success, trigger: copied)
        .task(id: copied) {
            guard copied > 0 else { return }
            showsCheck = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { showsCheck = false }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.subheadline.weight(.medium))
            .frame(width: 32, height: 32)
            .background(Color(uiColor: .tertiarySystemFill), in: .circle)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}
