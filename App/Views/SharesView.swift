import CoveKit
import SwiftUI

/// 我的分享：新的在上，失效的也留着，方便清理。
struct SharesView: View {
    let shares: ShareCenter
    @State private var revoking: SharedLink?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            if let problem = shares.problem, shares.hasLoaded {
                RetryRow(problem: problem) { await shares.reload() }
            }
            Section {
                ForEach(shares.links) { link in
                    NavigationLink {
                        SharedLinkView(link: link, source: nil, shares: shares).hidesTabBarWithTransition()
                    } label: {
                        SharedLinkRow(link: link)
                    }
                    .swipeActions(edge: .leading) {
                        if !link.isExpired {
                            Button("拷贝链接", systemImage: "doc.on.doc") {
                                UIPasteboard.general.url = link.url
                                shares.announce("已拷贝链接")
                            }
                            .tint(.blue)
                        }
                    }
                    // 要先确认，所以不让一划到底，也不用会让行先消失的 destructive。
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("取消分享", systemImage: "xmark") { revoking = link }.tint(.red)
                    }
                    .task(id: shares.revision) {
                        if link.id == shares.links.last?.id { await shares.loadMore() }
                    }
                }
            } footer: {
                if shares.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .animation(Motion.standard(reduceMotion), value: shares.links.map(\.id))
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay { placeholder }
        .navigationTitle("我的分享")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "取消分享“\(revoking?.name ?? "")”？",
            isPresented: Binding { revoking != nil } set: { if !$0 { revoking = nil } }, presenting: revoking
        ) { link in
            Button("保留", role: .cancel) {}
            Button("取消分享", role: .destructive) { Task { _ = await shares.revoke(link) } }
        } message: { _ in
            Text("链接会马上打不开，文件还在。")
        }
        .task { await shares.reload() }
    }

    @ViewBuilder private var placeholder: some View {
        if !shares.hasLoaded, let problem = shares.problem {
            ContentUnavailableView {
                Label(problem, systemImage: "wifi.exclamationmark")
            } description: {
                Text("检查一下网络，或者确认服务器开着。")
            } actions: {
                Button("重试") { Task { await shares.reload() } }.buttonStyle(.glass).controlSize(.small)
            }
        } else if !shares.hasLoaded {
            ProgressView()
        } else if shares.links.isEmpty {
            ContentUnavailableView("还没有分享", systemImage: "link", description: Text("在文件上长按，选“分享链接”。"))
        }
    }
}

struct SharedLinkRow: View {
    let link: SharedLink
    /// 已经知道是哪个文件时，改成显示什么时候建的。
    var showsName = true

    var body: some View {
        HStack(spacing: 12) {
            if showsName {
                Image(systemName: link.isFolder ? "folder.fill" : FileKind(name: link.name).image)
                    .font(.title2)
                    .foregroundStyle(link.isFolder ? Color.accentColor : Color.secondary)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(showsName ? link.name : link.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .lineLimit(1).truncationMode(.middle)
                Text(link.isExpired ? "已失效" : detail)
                    .font(.footnote)
                    .foregroundStyle(link.isExpired ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [link.terms.expires.map { "\($0.formatted(.relative(presentation: .numeric)))到期" } ?? "永久有效"]
        if let left = link.terms.downloads { parts.append("还能下载 \(left) 次") }
        if link.password != nil { parts.append("有密码") }
        return parts.joined(separator: " · ")
    }
}

/// 一条链接的详情。有效期和次数选了就生效。
struct SharedLinkView: View {
    @State private var link: SharedLink
    let source: CloudreveURI?
    let shares: ShareCenter

    @State private var isSaving = false
    @State private var isConfirmingRevoke = false
    @Environment(\.dismiss) private var dismiss

    init(link: SharedLink, source: CloudreveURI?, shares: ShareCenter) {
        _link = State(initialValue: link)
        self.source = source
        self.shares = shares
    }

    /// 失效以后服务器不肯说分享的是哪个文件，只有从文件那边进来才改得了。
    private var canChange: Bool { !link.isExpired || source != nil }

    var body: some View {
        List {
            Section {
                LinkRow(url: link.url)
                if let password = link.password {
                    LabeledContent("密码") { Text(password).textSelection(.enabled) }
                    Button("拷贝不带密码的链接") {
                        UIPasteboard.general.url = link.urlWithoutPassword
                        shares.announce("已拷贝")
                    }
                }
            } footer: {
                if link.isExpired {
                    Text(canChange ? "已经失效，改一下有效期或次数就能重新打开。" : "已经失效：到期了、次数用完了，或者文件已经删除。").foregroundStyle(.red)
                } else if link.password != nil {
                    Text("上面的链接已经带着密码，打开就能看。")
                }
            }
            if canChange {
                Section {
                    choice("有效期", value: link.terms.expires.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "永久") {
                        ForEach(ShareChoice.days, id: \.self) { days in
                            Button(days.map { "从现在起 \($0) 天" } ?? "永久") { change { $0.expires = ShareChoice.date(days: days) } }
                        }
                    }
                    // 次数用完了的先给次数，不然服务器会当成不限。
                    .disabled(link.terms.downloads == 0)
                    choice("还能下载", value: link.terms.downloads == 0 ? "已用完" : ShareChoice.title(downloads: link.terms.downloads)) {
                        ForEach(ShareChoice.downloads, id: \.self) { count in
                            Button(ShareChoice.title(downloads: count)) { change { $0.downloads = count } }
                        }
                    }
                } footer: {
                    Text("密码不能改。要换密码，就取消这条，再重新分享。")
                }
            }
            Section {
                LabeledContent("看过", value: "\(link.visits) 次")
                LabeledContent("下载过", value: "\(link.downloads) 次")
                LabeledContent("创建时间", value: link.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            Section {
                Button("取消分享", role: .destructive) { isConfirmingRevoke = true }
                    .confirmationDialog("链接会马上打不开，文件还在。", isPresented: $isConfirmingRevoke, titleVisibility: .visible) {
                        Button("取消分享", role: .destructive) { revoke() }
                    }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle(link.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ title: String, value: String, @ViewBuilder options: () -> some View) -> some View {
        LabeledContent(title) {
            Menu {
                options()
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .disabled(isSaving)
        }
    }

    /// 先显示新的，没成再退回来。
    private func change(_ edit: (inout ShareTerms) -> Void) {
        let old = link
        var terms = link.terms
        edit(&terms)
        guard terms != old.terms, !isSaving else { return }
        link = old.with(terms)
        isSaving = true
        Task {
            link = await shares.change(old, to: terms, source: source) ?? old
            isSaving = false
        }
    }

    private func revoke() {
        Task {
            if await shares.revoke(link) { dismiss() }
        }
    }
}
