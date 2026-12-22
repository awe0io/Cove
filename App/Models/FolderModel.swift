import CoveKit
import Foundation
import Observation

/// 一个文件夹的内容：先取一页，滚到底再取下一页。
@MainActor @Observable final class FolderModel {
    let uri: CloudreveURI
    private(set) var files: [RemoteFile] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    /// 出错时留着已有的内容，只在顶上放一行。
    private(set) var problem: String?

    /// 正在取下一页（后台刷新不算，免得列表底下每隔一会儿转一次圈）。
    private(set) var isLoadingMore = false
    /// 每次换上新内容加一。列表最后一行靠它再问一次要不要翻页，翻页被刷新打断也接得上。
    private(set) var revision = 0

    private(set) var order: FileOrder

    @ObservationIgnored private let client: CloudreveClient
    @ObservationIgnored private var next: PageCursor?
    /// `files` 和 `next` 是按哪种排序取回来的。换排序没成功时和 `order` 不一样，这时不能接着翻页。
    @ObservationIgnored private var loadedOrder: FileOrder?
    /// 换排序、刷新后，之前发出去的请求回来就不要了。
    @ObservationIgnored private var generation = 0

    init(uri: CloudreveURI, client: CloudreveClient, order: FileOrder) {
        self.uri = uri
        self.client = client
        self.order = order
    }

    func load(by order: FileOrder) async {
        self.order = order
        await reload()
    }

    /// 停在这一页时定时刷新，别处的改动也能看到；连不上就越等越久。离开这一页时任务会被取消。
    func keepFresh(isActive: @MainActor () -> Bool) async {
        var wait = 30
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            guard isActive(), !isLoading else { continue }
            await reload()
            wait = problem == nil ? 30 : min(wait * 2, 240)
        }
    }

    /// 重新取已经显示的那么多页，内容整体换上，不先清空，滚动位置不跳。
    func reload() async {
        generation += 1
        let current = generation
        let order = order
        isLoading = true
        isLoadingMore = false
        do {
            var fresh: [RemoteFile] = []
            var cursor: PageCursor?
            let wanted = files.count
            repeat {
                let page = try await client.list(uri, cursor: cursor, order: order)
                guard current == generation else { return }
                fresh += page.files
                cursor = page.pagination.next
            } while cursor != nil && fresh.count < wanted
            files = Self.unique(fresh)
            next = cursor
            loadedOrder = order
            hasLoaded = true
            problem = nil
            isLoading = false
            revision += 1
        } catch {
            finish(current, with: error)
        }
    }

    func loadMore(after file: RemoteFile) async {
        guard file.id == files.last?.id, let next, !isLoading, loadedOrder == order else { return }
        let current = generation
        isLoading = true
        isLoadingMore = true
        do {
            let page = try await client.list(uri, cursor: next, order: order)
            guard current == generation else { return }
            files = Self.unique(files + page.files)
            self.next = page.pagination.next
            problem = nil
            isLoading = false
            isLoadingMore = false
            revision += 1
        } catch {
            finish(current, with: error)
        }
    }

    private func finish(_ current: Int, with error: any Error) {
        guard current == generation else { return }
        isLoading = false
        isLoadingMore = false
        if error is CancellationError { return }
        problem = (error as? CloudreveError)?.userMessage ?? CloudreveError.unreachable.userMessage
    }

    private static func unique(_ files: [RemoteFile]) -> [RemoteFile] {
        var seen = Set<String>()
        return files.filter { seen.insert($0.id).inserted }
    }
}
