import CoveKit
import Foundation
import Network
import Observation
import PhotosUI
import SwiftUI

/// 这个账号的上传。每个文件一条线走到底：建会话 → 一块一块传 → 收尾 → 到服务器上核对。
/// 每走一步都存盘；块由系统后台会话传，App 切走也不停。
@MainActor @Observable final class UploadCenter {
    private(set) var items: [UploadItem] = []
    /// 还在从相册或“文件”里拷出来的数量。
    private(set) var preparing = 0
    /// 连不上服务器、正等着重试的。
    private(set) var offline: Set<UUID> = []
    /// 按最近的速度估的剩余秒数。
    private(set) var remaining: TimeInterval?
    /// 刚刚全部传完，底栏上方绿一下。
    private(set) var justFinished = false
    /// 正在问哪个文件重名怎么办。
    var asking: UploadItem?

    /// 正在传的那一块已经发出去的字节数。
    private var sending: [UUID: Int64] = [:]

    @ObservationIgnored private let client: CloudreveClient
    @ObservationIgnored private let actions: FileActions
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let uploader = BackgroundUploader.shared
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    /// 已经交给系统在传的。这时 App 被挂起也没关系。
    @ObservationIgnored private var inFlight: Set<UUID> = []
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var wakeups = 0
    @ObservationIgnored private var speed: (time: Date, sent: Int64, rate: Double)?
    @ObservationIgnored private var isClosed = false

    /// 同时传几个文件。同一个文件的块始终一块接一块。
    private static let limit = 2

    /// 会话失效过、已经从头来过一次了。
    private struct SessionLost: Error {}

    init(client: CloudreveClient, actions: FileActions, storageKey: String) {
        self.client = client
        self.actions = actions
        root = URL.applicationSupportDirectory.appending(path: "Uploads/\(storageKey)", directoryHint: .isDirectory)
        load()
        uploader.onProgress { [weak self] key, sent in
            guard let self else { return }
            Task { @MainActor in self.progressed(key, sent) }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied, let self else { return }
            Task { @MainActor in self.wakeups += 1 }
        }
        monitor.start(queue: .main)
        pump()
    }

    // MARK: 给界面看的

    var active: [UploadItem] { items.filter(\.isActive) }
    var failed: [UploadItem] { items.filter { if case .failed = $0.stage { true } else { false } } }
    var conflicts: [UploadItem] { items.filter { $0.stage == .conflict } }

    func unfinished(in folder: CloudreveURI) -> [UploadItem] { items.filter { $0.folder == folder && $0.stage != .done } }

    func fraction(_ item: UploadItem) -> Double {
        guard item.size > 0 else { return item.stage == .done ? 1 : 0 }
        return min(1, Double(item.finishedBytes + (sending[item.id] ?? 0)) / Double(item.size))
    }

    var totalFraction: Double {
        let total = active.reduce(0) { $0 + $1.size }
        return total > 0 ? min(1, Double(active.reduce(0) { $0 + sentBytes($1) }) / Double(total)) : 0
    }

    /// 列表里服务器给的占位，自己这边已经有一行在显示进度。
    func isOwnPlaceholder(_ file: RemoteFile) -> Bool {
        guard let id = file.metadata?["sys:upload_session_id"] else { return false }
        return items.contains { $0.session?.id == id && $0.stage != .done }
    }

    // MARK: 添加

    func add(_ picks: [PhotosPickerItem], to folder: CloudreveURI) {
        prepare(picks.count, to: folder) { index in
            try await picks[index].loadTransferable(type: PickedFile.self)?.url
        }
    }

    func add(_ urls: [URL], to folder: CloudreveURI) {
        prepare(urls.count, to: folder) { index in
            let source = urls[index]
            let isScoped = source.startAccessingSecurityScopedResource()
            defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
            let holder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
            let copy = holder.appending(path: source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
    }

    /// 一个一个拷进自己的目录再排队：原来那份随时可能被删、被收回权限。
    private func prepare(_ count: Int, to folder: CloudreveURI, _ copy: @escaping @Sendable (Int) async throws -> URL?) {
        guard count > 0 else { return }
        preparing += count
        let batch = UUID()
        Task {
            var lost = 0
            for index in 0..<count {
                if let file = try? await Task.detached(operation: { try await copy(index) }).value, enqueue(file, to: folder, batch: batch) {} else { lost += 1 }
                preparing -= 1
            }
            if lost > 0, !isClosed { actions.notice = .init(text: "有 \(lost) 项没能读取，可能是手机空间不够，或还没从 iCloud 下载下来") }
        }
    }

    private func enqueue(_ file: URL, to folder: CloudreveURI, batch: UUID) -> Bool {
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        guard !isClosed, let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]),
              values.isDirectory != true, let size = values.fileSize else { return false }
        let item = UploadItem(
            name: file.lastPathComponent, size: Int64(size), lastModified: values.contentModificationDate, folder: folder, batch: batch
        )
        do {
            try FileManager.default.createDirectory(at: directory(item.id), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: source(item.id))
        } catch { return false }
        items.append(item)
        save()
        pump()
        return true
    }

    // MARK: 用户的操作

    func retry(_ item: UploadItem) {
        guard case .failed = item.stage else { return }
        update(item.id) { $0.reset() }
        pump()
    }

    func retryAll() { failed.forEach(retry) }

    /// 停掉并从列表里去掉；服务器上的占位也清掉。
    func remove(_ item: UploadItem) {
        running[item.id]?.cancel()
        abandonSession(item)
        items.removeAll { $0.id == item.id }
        forget(item.id)
        save()
    }

    func clearDone() {
        items.removeAll { $0.stage == .done }
        save()
    }

    func resolve(_ item: UploadItem, _ resolution: UploadItem.Resolution, wholeBatch: Bool) {
        for other in items where other.id == item.id || (wholeBatch && other.batch == item.batch && other.stage != .done) {
            if resolution == .skip, other.stage == .conflict {
                remove(other)
            } else {
                // 同一批里还没轮到的也记下，遇到重名就照办。
                update(other.id) {
                    $0.resolution = resolution
                    if $0.stage == .conflict { $0.stage = .waiting }
                }
            }
        }
        asking = conflicts.first
        pump()
    }

    /// 回到前台：不等了，马上再试。
    func wake() {
        wakeups += 1
        pump()
    }

    /// 切到后台、被系统叫起来时用：等手头的步骤走到“交给系统传”为止。
    func continueInBackground() async {
        for _ in 0..<100 where preparing > 0 || running.keys.contains(where: { !inFlight.contains($0) && !offline.contains($0) }) {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// 登录失效：先停下，排着的留在本机，同一个账号再登录时接着传。
    func suspend() {
        isClosed = true
        monitor.cancel()
        running.values.forEach { $0.cancel() }
        uploader.cancelAll()
    }

    /// 退出登录：当场停掉并删光本机的队列，同一个账号马上再登录也碰不到旧的。
    /// 返回的那一步去清服务器上的占位，要趁令牌还有效时做。
    func close() -> @MainActor () async -> Void {
        suspend()
        let unfinished = items.filter { $0.stage != .done }
        items = []
        try? FileManager.default.removeItem(at: root)
        return { [client] in
            for item in unfinished { await Self.cancel(item, client) }
        }
    }

    // MARK: 一个文件从头到尾

    private func pump() {
        guard !isClosed else { return }
        while running.count < Self.limit, let next = items.first(where: { $0.isActive && running[$0.id] == nil }) {
            let id = next.id
            running[id] = Task {
                await run(id)
                running[id] = nil
                offline.remove(id)
                sending[id] = nil
                pump()
            }
        }
        if running.isEmpty { (speed, remaining) = (nil, nil) }
    }

    private func run(_ id: UUID) async {
        var failures = 0
        var hasRestarted = false
        while !Task.isCancelled, let item = item(id), item.isActive {
            let progress = item.finished.count
            do {
                let file = try await advance(id)
                try Task.checkCancellation()
                complete(id, file)
                return
            } catch is CancellationError {
                return
            } catch is SessionLost {
                if hasRestarted { return fail(id, CloudreveError.server(code: 40011, message: "")) }
                hasRestarted = true
                update(id) { $0.reset() }
            } catch let error as CloudreveError {
                switch error {
                case .signedOut: return
                case .server(40004, _, _) where self.item(id)?.session == nil:
                    guard settleConflict(id) else { return }
                case .unreachable, .contentUnreachable, .invalidResponse:
                    // 有进展就重新数。
                    failures = (self.item(id)?.finished.count ?? 0) > progress ? 1 : failures + 1
                    // 断网就一直等；网是通的、只是存储地址不对或反向代理出错，试几次就说出来。
                    if error != .unreachable, failures > 4 { return fail(id, error) }
                    offline.insert(id)
                    await pause(min(2 << min(failures, 4), 30))
                    offline.remove(id)
                default: return fail(id, error)
                }
            } catch {
                return fail(id, error)
            }
        }
    }

    /// 从停下的地方往下走，直到服务器上看得到这个文件。
    private func advance(_ id: UUID) async throws -> RemoteFile {
        guard var item = item(id) else { throw CancellationError() }
        if let session = item.session, session.isExpired() {
            // 可能 App 没在运行时就传完了，隔了很久才打开。先看文件在不在，别重传、更别和它重名。
            if let file = try await client.uploadedFile(item.uri, size: item.size, replacing: item.replacing) { return file }
            throw SessionLost()
        }
        if item.session == nil { item = try await open(item) }
        guard let session = item.session, let route = session.route else { throw CancellationError() }

        let chunks = session.chunks(of: item.size)
        for (index, range) in chunks.enumerated() where item.finished[index] == nil {
            guard let etag = try await send(item, session, route, index: index, range: range, isWhole: chunks.count == 1) else {
                // 服务器已经收齐了，只是上次没收到回答。
                if let file = try await client.uploadedFile(item.uri, size: item.size, replacing: item.replacing) { return file }
                throw SessionLost()
            }
            item.finished[index] = etag
            sending[id] = nil
            update(id) { $0.finished[index] = etag }
        }

        update(id) { $0.stage = .finishing }
        do {
            try await client.finishUpload(session, etags: item.finished)
        } catch {
            // 可能其实成了，只是没收到回答。
            if let file = try? await client.uploadedFile(item.uri, size: item.size, replacing: item.replacing) { return file }
            throw error
        }
        for _ in 0..<5 {
            if let file = try await client.uploadedFile(item.uri, size: item.size, replacing: item.replacing) { return file }
            try await Task.sleep(for: .seconds(1))
        }
        throw CloudreveError.uploadNotConfirmed
    }

    private func open(_ item: UploadItem) async throws -> UploadItem {
        // 4.6.0 一定要给存储策略的编号，从目录列表里拿。
        guard let policy = try await client.list(item.folder, pageSize: 1).storagePolicy else { throw CloudreveError.invalidResponse(status: 200) }
        if policy.maxSize > 0, item.size > policy.maxSize { throw CloudreveError.server(code: 40049, message: "") }
        let overwriting = item.resolution == .overwrite
        // 发出去就要等到会话编号，中途取消也一样，不然服务器上会留一个没人管的占位。
        let (session, replacing) = try await actions.inOrder(for: item.uri) { [client] in
            if let stale = item.stale {
                do { try await client.cancelUpload(stale, of: item.uri) } catch CloudreveError.unreachable {
                    throw CloudreveError.unreachable
                } catch {}
            }
            let replacing = try await (overwriting ? Self.version(of: item.uri, client) : nil)
            let session = try await client.createUpload(
                to: item.uri, size: item.size, lastModified: item.lastModified, policyID: policy.id, overwriting: overwriting
            )
            // 等的时候用户取消了：就在队里清掉，后面再传同名的才不会撞上这个占位。
            guard self.item(item.id) != nil else {
                try? await client.cancelUpload(session, of: item.uri)
                throw CancellationError()
            }
            return (session, replacing)
        }
        update(item.id) {
            $0.session = session
            $0.stale = nil
            $0.replacing = replacing
            $0.finished = [:]
            $0.stage = .uploading
        }
        return self.item(item.id) ?? item
    }

    private static func version(of uri: CloudreveURI, _ client: CloudreveClient) async throws -> String? {
        do { return try await client.info(uri).primaryEntity } catch let error as CloudreveError where error.code == 40016 { return nil }
    }

    /// 传一块，返回 ETag（没有就是空串）；会话没了返回 nil。
    private func send(
        _ item: UploadItem, _ session: UploadSession, _ route: UploadSession.Route, index: Int, range: Range<Int64>, isWhole: Bool
    ) async throws -> String? {
        let whole = source(item.id)
        let part = isWhole ? whole : directory(item.id).appending(path: "part-\(index)")
        if !isWhole { try await Task.detached { try Self.cut(range, of: whole, to: part) }.value }
        defer { if !isWhole { try? FileManager.default.removeItem(at: part) } }

        var hasNewToken = false
        var attempts = 0
        while true {
            let token = try await (route == .local ? client.accessToken() : "")
            let request = try client.chunkRequest(session, index: index, accessToken: token)
            inFlight.insert(item.id)
            defer { inFlight.remove(item.id) }
            let reply: BackgroundUploader.Reply
            do {
                reply = try await uploader.send(request, file: part, key: "\(item.id)/\(session.id)/\(index)")
            } catch CloudreveError.unreachable where request.url.map({ !client.server.isSameOrigin($0) }) == true {
                throw CloudreveError.contentUnreachable(host: request.url?.host() ?? "")
            }
            inFlight.remove(item.id)
            switch ChunkOutcome.of(route, status: reply.status, etag: reply.etag, body: reply.body) {
            case .done(let etag): return etag ?? ""
            case .needsCheck:
                // 40011 也可能只是令牌过期：换一个再传一次，还不行才是会话没了。
                guard route == .local, !hasNewToken else { return nil }
                hasNewToken = true
                _ = try await client.replaceAccessToken(token)
            case .retry:
                attempts += 1
                if attempts > 3 { throw CloudreveError.invalidResponse(status: reply.status) }
                try await Task.sleep(for: .seconds(1 << attempts))
            case .rejected(let error): throw error
            }
        }
    }

    /// 把这一块单独存成文件：后台会话只能从文件传。
    /// 已经有的那份不动，系统可能正在传它；写好了才改成正式的名字，所以有就是完整的。
    private nonisolated static func cut(_ range: Range<Int64>, of source: URL, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        let draft = destination.appendingPathExtension("draft")
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: draft)
        let output = try FileHandle(forWritingTo: draft)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(range.lowerBound))
        var left = range.count
        while left > 0 {
            try autoreleasepool {
                guard let data = try input.read(upToCount: min(left, 1 << 20)), !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                try output.write(contentsOf: data)
                left -= data.count
            }
        }
        try FileManager.default.moveItem(at: draft, to: destination)
    }

    // MARK: 结果

    private func complete(_ id: UUID, _ file: RemoteFile) {
        guard let item = item(id) else { return }
        try? FileManager.default.removeItem(at: directory(id))
        // 先让文件出现在列表里，再收起上传的那一行，中间不会空一下。
        actions.uploaded(file, to: item.folder)
        update(id) { $0.stage = .done }
        guard active.isEmpty, preparing == 0 else { return }
        justFinished = failed.isEmpty && conflicts.isEmpty
        Task {
            try? await Task.sleep(for: .seconds(2))
            justFinished = false
        }
    }

    private func fail(_ id: UUID, _ error: any Error) {
        let message = (error as? CloudreveError)?.userMessage ?? "读不到要上传的文件，请重新选择"
        update(id) { $0.stage = .failed(message) }
    }

    /// 重名。用户已经说过怎么办就照办并返回 true，没说过就停下来问。
    private func settleConflict(_ id: UUID) -> Bool {
        guard let item = item(id) else { return false }
        switch item.resolution {
        case .keepBoth:
            update(id) {
                $0.copyNumber += 1
                $0.name = FileName.numbered($0.originalName, $0.copyNumber)
            }
            return true
        case .skip:
            items.removeAll { $0.id == id }
            forget(id)
            save()
            return false
        case .overwrite:
            // 已经选了覆盖还说重名：别的设备正在传同一个文件。
            fail(id, CloudreveError.server(code: 40073, message: ""))
            return false
        case nil:
            update(id) { $0.stage = .conflict }
            if asking == nil { asking = self.item(id) }
            return false
        }
    }

    private func abandonSession(_ item: UploadItem) {
        guard item.stage != .done else { return }
        // 和建会话排同一队：取消后马上再传同名文件，要等占位清完。
        actions.afterOthers { [client] in await Self.cancel(item, client) }
    }

    private static func cancel(_ item: UploadItem, _ client: CloudreveClient) async {
        for session in [item.session, item.stale].compactMap(\.self) { try? await client.cancelUpload(session, of: item.uri) }
    }

    /// 等几秒再试；网络恢复或回到前台就提前醒。
    private func pause(_ seconds: Int) async {
        let start = wakeups
        for _ in 0..<seconds {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled || wakeups != start { return }
        }
    }

    // MARK: 进度

    private func sentBytes(_ item: UploadItem) -> Int64 { min(item.size, item.finishedBytes + (sending[item.id] ?? 0)) }

    private func progressed(_ key: String, _ sent: Int64) {
        guard let id = key.split(separator: "/").first.flatMap({ UUID(uuidString: String($0)) }), running[id] != nil else { return }
        sending[id] = sent
        let total = active.reduce(0) { $0 + sentBytes($1) }
        guard let last = speed, total >= last.sent else { return speed = (.now, total, 0) }
        let elapsed = Date.now.timeIntervalSince(last.time)
        guard elapsed >= 1 else { return }
        let rate = Double(total - last.sent) / elapsed
        // 和之前的平均一下，数字不乱跳。
        let smooth = last.rate == 0 ? rate : last.rate * 0.8 + rate * 0.2
        speed = (.now, total, smooth)
        let left = active.reduce(0) { $0 + $1.size } - total
        remaining = smooth > 0 ? Double(left) / smooth : nil
    }

    // MARK: 存盘

    private func item(_ id: UUID) -> UploadItem? { items.first { $0.id == id } }

    private func update(_ id: UUID, _ change: (inout UploadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        save()
    }

    private func forget(_ id: UUID) {
        try? FileManager.default.removeItem(at: directory(id))
        if asking?.id == id { asking = nil }
    }

    private func directory(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    private func source(_ id: UUID) -> URL { directory(id).appending(path: "source", directoryHint: .notDirectory) }
    private var ledger: URL { root.appending(path: "items.json", directoryHint: .notDirectory) }

    private func load() {
        guard let data = try? Data(contentsOf: ledger), let saved = try? JSONDecoder().decode([UploadItem].self, from: data) else { return }
        items = saved.filter { $0.stage != .done }
    }

    private func save() {
        guard !isClosed else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try? JSONEncoder().encode(items).write(to: ledger, options: .atomic)
    }
}
