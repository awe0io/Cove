import CoveKit
import SwiftUI

/// 搜这个文件夹和它里面的所有文件夹。只选类型不输名字，就是列出这一类的全部。
struct SearchResults: View {
    let folder: CloudreveURI
    let text: String
    let account: ActiveAccount
    let sheets: FileSheets

    @State private var category: SearchCategory?
    @State private var model: FolderModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Request: Hashable {
        let name: String
        /// 有名字时按类型筛在手机上做，换类型不用重新搜。
        let category: SearchCategory?
    }

    private struct More: Hashable {
        let category: SearchCategory?
        let revision: Int?
        let count: Int
    }

    private var actions: FileActions { account.actions }
    private var name: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: Request { Request(name: name, category: name.isEmpty ? category : nil) }

    private var files: [RemoteFile] {
        guard let model else { return [] }
        let files = actions.visible(model.files)
        guard let category, !name.isEmpty else { return files }
        return files.filter(category.matches)
    }

    var body: some View {
        let files = files
        List {
            if let model {
                if let problem = model.problem, model.hasLoaded {
                    RetryRow(problem: problem) { await model.reload() }
                }
                Section {
                    ForEach(files) { file in
                        FileItem(file: file, siblings: files, note: note(file), account: account, sheets: sheets)
                            .task(id: model.revision) {
                                if file.id == files.last?.id { await model.loadMore() }
                            }
                    }
                } footer: {
                    if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
                }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
        .animation(Motion.standard(reduceMotion), value: files.map(\.id))
        .overlay { placeholder(isEmpty: files.isEmpty) }
        .safeAreaBar(edge: .top) { chips }
        .task(id: request) { await search() }
        // 有改动生效后重新取，改了名、移走了的才对得上。
        .onChange(of: actions.revision) { if let model { Task { await model.reload() } } }
        // 按类型筛掉太多、不够一屏时接着往后取。
        .task(id: More(category: category, revision: model?.revision, count: files.count)) {
            while let model, model.hasMore, model.problem == nil, self.files.count < 20, !Task.isCancelled {
                if model.isLoading { try? await Task.sleep(for: .milliseconds(100)) } else { await model.loadMore() }
            }
        }
        .sensoryFeedback(.selection, trigger: category)
    }

    private func search() async {
        let request = request
        guard !request.name.isEmpty || request.category != nil else {
            model = nil
            return
        }
        // 边打字边搜，停一下再发。只换类型的不用等。
        if !request.name.isEmpty {
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
        }
        let uri = if let category = request.category { folder.searching(category) } else { folder.searching(request.name) }
        let fresh = FolderModel(uri: uri, client: account.client, order: FileOrder(key: .updatedAt, ascending: false))
        // 第一次搜先显示转圈；之后留着上一次的结果，等新的回来再换。
        if model == nil { model = fresh }
        await fresh.reload()
        guard !Task.isCancelled else { return }
        actions.track(fresh)
        model = fresh
    }

    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        if let model {
            if isEmpty, model.hasLoaded, model.hasMore {
                // 还没取完，不能说没找到；连不上时顶上那行会说。
                if model.problem == nil { ProgressView() }
            } else {
                FolderPlaceholder(
                    model: model, isEmpty: isEmpty,
                    emptyTitle: "没有找到", emptyImage: "magnifyingglass", emptyHint: "换个词，或者去掉类型再试试。"
                )
            }
        } else {
            ContentUnavailableView(
                "按名字搜索", systemImage: "magnifyingglass", description: Text("会搜到子文件夹里。也可以只选一种类型。")
            )
        }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(SearchCategory.allCases, id: \.self) { item in
                        let isOn = category == item
                        Button { category = isOn ? nil : item } label: {
                            Label(item.title, systemImage: item.image)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .glassEffect(
                                    isOn ? .regular.tint(.accentColor.opacity(0.22)).interactive() : .regular.interactive(), in: .capsule
                                )
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// 在哪个文件夹里。搜出来的分散在各处，光看名字分不清。
    private func note(_ file: RemoteFile) -> String {
        let place = file.uri.path.dropLast().last ?? "文件"
        let time = file.updatedAt.formatted(.relative(presentation: .named))
        return "\(place) · \(time)"
    }
}

private extension SearchCategory {
    var title: String {
        switch self {
        case .image: "图片"
        case .video: "视频"
        case .audio: "音频"
        case .document: "文档"
        }
    }

    var image: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .document: "doc.text"
        }
    }
}
