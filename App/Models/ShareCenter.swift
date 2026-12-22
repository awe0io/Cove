import CoveKit
import Foundation
import Observation

/// 分享链接都走这里：建、改、取消，还有“我的分享”那张表。整个账号共用一个。
@MainActor @Observable final class ShareCenter {
    private(set) var links: [SharedLink] = []
    private(set) var hasLoaded = false
    private(set) var isLoadingMore = false
    private(set) var problem: String?
    /// 每次换上新内容加一，最后一行靠它再问一次要不要翻页。
    private(set) var revision = 0

    @ObservationIgnored private let client: CloudreveClient
    @ObservationIgnored private let actions: FileActions
    @ObservationIgnored private var next: PageCursor?
    /// 改了链接、重新取过之后，之前发出去的请求回来就不要了。
    @ObservationIgnored private var generation = 0

    init(client: CloudreveClient, actions: FileActions) { (self.client, self.actions) = (client, actions) }

    // MARK: 列表

    /// 重新取已经显示的那么多条，整体换上，不先清空。
    func reload() async {
        generation += 1
        let current = generation
        isLoadingMore = false
        do {
            var fresh: [SharedLink] = []
            var cursor: PageCursor?
            let wanted = links.count
            repeat {
                let page = try await client.sharedLinks(cursor: cursor)
                guard current == generation else { return }
                fresh += page.links
                cursor = page.next
            } while cursor != nil && fresh.count < wanted
            show(fresh, next: cursor)
        } catch {
            fail(current, error)
        }
    }

    func loadMore() async {
        guard let next, !isLoadingMore else { return }
        let current = generation
        isLoadingMore = true
        do {
            let page = try await client.sharedLinks(cursor: next)
            guard current == generation else { return }
            show(links + page.links, next: page.next)
        } catch {
            fail(current, error)
        }
    }

    private func show(_ fresh: [SharedLink], next: PageCursor?) {
        var seen = Set<String>()
        links = fresh.filter { seen.insert($0.id).inserted }
        self.next = next
        hasLoaded = true
        isLoadingMore = false
        problem = nil
        revision += 1
    }

    private func fail(_ current: Int, _ error: any Error) {
        guard current == generation else { return }
        isLoadingMore = false
        if error is CancellationError { return }
        problem = (error as? CloudreveError ?? .unreachable).userMessage
    }

    // MARK: 改动

    func links(of file: RemoteFile) async -> [SharedLink] { (try? await client.sharedLinks(of: file.uri)) ?? [] }

    /// 和改名、移动排同一队，免得拿着旧地址去分享。没成就说明原因，返回 nil。
    func create(for file: RemoteFile, password: String?, terms: ShareTerms) async -> URL? {
        do {
            return try await actions.inOrder(for: file.uri) { [client] in
                try await client.share(file.uri, password: password, terms: terms)
            }
        } catch {
            report("没能分享“\(file.name)”", error)
            return nil
        }
    }

    /// `source` 不知道就问服务器。成了返回改好的链接。
    func change(_ link: SharedLink, to terms: ShareTerms, source: CloudreveURI?) async -> SharedLink? {
        do {
            let known: CloudreveURI
            if let source { known = source } else { known = try await client.source(of: link) }
            try await client.update(link, source: known, terms: terms)
            let changed = link.with(terms)
            generation += 1
            isLoadingMore = false
            if let index = links.firstIndex(where: { $0.id == link.id }) { links[index] = changed }
            revision += 1
            return changed
        } catch {
            report("没能修改", error)
            return nil
        }
    }

    /// 先从表里拿掉，没成再重新取回来。
    func revoke(_ link: SharedLink) async -> Bool {
        generation += 1
        isLoadingMore = false
        links.removeAll { $0.id == link.id }
        revision += 1
        do {
            try await client.unshare(link)
            return true
        } catch let error as CloudreveError where error.code == 404 {
            return true
        } catch {
            report("没能取消分享", error)
            await reload()
            return false
        }
    }

    /// 拷贝好了这类小事，顶上说一声。
    func announce(_ text: String) { actions.notice = .init(text: text, isSuccess: true) }

    private func report(_ failure: String, _ error: any Error) {
        if error is CancellationError || error as? CloudreveError == .signedOut { return }
        let reason = switch error as? CloudreveError ?? .unreachable {
        case let error where error.code == 40007: "这个账号没有分享的权限"
        case let error: error.userMessage
        }
        actions.notice = .init(text: "\(failure)：\(reason)")
    }
}
