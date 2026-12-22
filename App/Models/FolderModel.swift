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

    var order: FileOrder {
        didSet { if order != oldValue { Task { await reload() } } }
    }

    @ObservationIgnored private let client: CloudreveClient
    @ObservationIgnored private var next: PageCursor?
    /// 换排序、刷新后，之前发出去的请求回来就不要了。
    @ObservationIgnored private var generation = 0

    init(uri: CloudreveURI, client: CloudreveClient, order: FileOrder) {
        self.uri = uri
        self.client = client
        self.order = order
    }

    /// 重新取已经显示的那么多页，内容整体换上，不先清空，滚动位置不跳。
    func reload() async {
        generation += 1
        let current = generation
        isLoading = true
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
            hasLoaded = true
            problem = nil
            isLoading = false
        } catch {
            finish(current, with: error)
        }
    }

    func loadMore(after file: RemoteFile) async {
        guard file.id == files.last?.id, let next, !isLoading else { return }
        let current = generation
        isLoading = true
        do {
            let page = try await client.list(uri, cursor: next, order: order)
            guard current == generation else { return }
            files = Self.unique(files + page.files)
            self.next = page.pagination.next
            problem = nil
            isLoading = false
        } catch {
            finish(current, with: error)
        }
    }

    private func finish(_ current: Int, with error: any Error) {
        guard current == generation else { return }
        isLoading = false
        if error is CancellationError { return }
        problem = (error as? CloudreveError)?.userMessage ?? CloudreveError.unreachable.userMessage
    }

    private static func unique(_ files: [RemoteFile]) -> [RemoteFile] {
        var seen = Set<String>()
        return files.filter { seen.insert($0.id).inserted }
    }
}
