import CoveKit
import Foundation
import Observation

/// 对文件动手的都走这里：先改界面，再告诉服务器，没成的退回来并说明。整个账号共用一个。
@MainActor @Observable final class FileActions {
    struct Deletion: Identifiable {
        let id = UUID()
        let files: [RemoteFile]
    }

    /// 已经显示出来、服务器还没建好的文件夹。
    struct NewFolder: Identifiable {
        let id = UUID()
        let uri: CloudreveURI
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
        var isSuccess = false
    }

    struct DestinationRequest: Identifiable {
        let id = UUID()
        let files: [RemoteFile]
        let isCopying: Bool
    }

    struct ShareRequest: Identifiable {
        let id = UUID()
        let files: [RemoteFile]
    }

    static let undoSeconds = 4

    /// 等着真正删除的那一批，撤销条显示它。时间到了才发给服务器：删了以后地址会变，不好找回。
    private(set) var deletion: Deletion?
    /// 已经从界面上拿掉、服务器还没确认的文件。按编号记，同名的新文件不受影响。
    private(set) var hidden: Set<String> = []
    /// 正在改名的文件先显示新名字。
    private(set) var newNames: [String: String] = [:]
    private(set) var newFolders: [NewFolder] = []
    /// 每次有改动生效就加一，显示着的列表靠它重新取。
    private(set) var revision = 0
    private(set) var isEmptyingTrash = false
    var notice: Notice?
    /// 多选时底栏上方的工具栏要用。
    var selection: FileSelection?
    /// 正在给哪些文件挑目标文件夹。
    var destinationRequest: DestinationRequest?
    /// 正在给哪些文件建分享链接。
    var shareRequest: ShareRequest?

    @ObservationIgnored private let client: CloudreveClient
    @ObservationIgnored private var countdown: Task<Void, Never>?
    /// 改动一个接一个发，免得“删掉 a”和“新建 a”撞在一起。
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var unfinished = 0
    @ObservationIgnored private let folders = NSHashTable<FolderModel>.weakObjects()

    init(client: CloudreveClient) { self.client = client }

    func track(_ folder: FolderModel) { folders.add(folder) }

    func visible(_ files: [RemoteFile]) -> [RemoteFile] {
        hidden.isEmpty ? files : files.filter { !hidden.contains($0.id) }
    }

    func newFolders(in folder: CloudreveURI) -> [NewFolder] { newFolders.filter { $0.uri.parent == folder } }

    /// 正在上传的还没传完；正在改名的地址马上要变，拿旧地址去删、去移会落空。都先不让动。
    func canAct(on file: RemoteFile) -> Bool { !file.isUploading && newNames[file.id] == nil }

    // MARK: 删除

    func delete(_ files: [RemoteFile]) {
        guard !files.isEmpty else { return }
        commitDeletion()
        hidden.formUnion(files.map(\.id))
        deletion = Deletion(files: files)
        countdown = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            if !Task.isCancelled { self?.commitDeletion() }
        }
    }

    func undoDeletion() {
        countdown?.cancel()
        guard let files = deletion?.files else { return }
        deletion = nil
        hidden.subtract(files.map(\.id))
    }

    /// 不等了，马上删。
    func commitDeletion() {
        countdown?.cancel()
        guard let files = deletion?.files else { return }
        deletion = nil
        enqueue { [client] actions in
            await actions.apply(to: files, failure: "没能删除", ignoring: [40016]) { try await client.delete($0) }
        }
    }

    /// 把还没发出去的都发完。
    func settle() async {
        commitDeletion()
        await queue?.value
    }

    /// 切到后台时不等倒计时，趁系统还给时间把没发完的都发出去。
    func settleInBackground() {
        guard deletion != nil || unfinished > 0 else { return }
        BackgroundTime.run { await self.settle() }
    }

    /// 上传要在服务器上占位时用：和别的改动排同一队。正等着删除同一个文件的，先真的删掉；
    /// 不相干的删除不受影响，照样留够撤销的时间。发出去就不会半路取消。
    func inOrder<Value: Sendable>(for uri: CloudreveURI, _ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        if deletion?.files.contains(where: { $0.uri == uri }) == true { commitDeletion() }
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Value, any Error>, Never>) in
            append { _ in
                do { continuation.resume(returning: .success(try await work())) } catch { continuation.resume(returning: .failure(error)) }
            }
        }
        return try result.get()
    }

    /// 排到队尾，不等结果。
    func afterOthers(_ work: @escaping @MainActor () async -> Void) { append { _ in await work() } }

    /// 传好了一个文件，马上放进正开着的列表。
    func uploaded(_ file: RemoteFile, to folder: CloudreveURI) {
        for model in folders.allObjects where model.uri == folder { model.place(file) }
        revision += 1
    }

    // MARK: 其他改动

    func createFolder(named name: String, in folder: CloudreveURI) {
        let new = NewFolder(uri: folder.appending(name))
        newFolders.append(new)
        enqueue { [client] actions in
            do {
                let created = try await client.createFolder(new.uri)
                for model in actions.folders.allObjects where model.uri == folder { model.place(created) }
            } catch {
                actions.report("没能新建文件夹", error)
            }
            actions.newFolders.removeAll { $0.id == new.id }
            actions.revision += 1
        }
    }

    func rename(_ file: RemoteFile, to name: String) {
        guard name != file.name, newNames[file.id] == nil else { return }
        newNames[file.id] = name
        enqueue { [client] actions in
            do {
                let renamed = try await client.rename(file.uri, to: name)
                actions.folders.allObjects.forEach { $0.replace(renamed) }
            } catch {
                actions.report("没能改名", error)
            }
            actions.newNames[file.id] = nil
            actions.revision += 1
        }
    }

    func move(_ files: [RemoteFile], to folder: CloudreveURI) {
        hidden.formUnion(files.map(\.id))
        enqueue { [client] actions in
            await actions.apply(to: files, failure: "没能移动") { try await client.move($0, to: folder) }
        }
    }

    func copy(_ files: [RemoteFile], to folder: CloudreveURI) {
        enqueue { [client] actions in
            do {
                let failures = try await client.move(files.map(\.uri), to: folder, copying: true)
                actions.report("没能复制", failures)
            } catch {
                actions.report("没能复制", error)
            }
            actions.revision += 1
        }
    }

    // MARK: 回收站

    func restore(_ files: [RemoteFile]) {
        hidden.formUnion(files.map(\.id))
        enqueue { [client] actions in
            await actions.apply(to: files, failure: "没能恢复", reasons: [
                40004: "原来的位置已经有同名的文件", 40016: "原来的文件夹已经不在了",
            ]) { try await client.restore($0) }
        }
    }

    func purge(_ files: [RemoteFile]) {
        hidden.formUnion(files.map(\.id))
        enqueue { [client] actions in
            await actions.apply(to: files, failure: "没能彻底删除", ignoring: [40016]) { try await client.purge($0) }
        }
    }

    /// 旧版服务器没有“清空”接口，所以先记下里面有哪些，再一批一批删，所有版本都一样。
    /// 清到一半又删进来的不在名单里，会留着。
    func emptyTrash() {
        guard !isEmptyingTrash else { return }
        isEmptyingTrash = true
        enqueue { [client] actions in
            do {
                var all: [RemoteFile] = []
                var cursor: PageCursor?
                repeat {
                    let page = try await client.list(.trash, cursor: cursor, pageSize: 200)
                    all += page.files
                    cursor = page.pagination.next
                } while cursor != nil
                var stuck = BatchFailures()
                for start in stride(from: 0, to: all.count, by: 200) {
                    let batch = Array(all[start..<min(start + 200, all.count)])
                    let failures = try await client.purge(batch.map(\.uri)).filter { $0.value != 40016 }
                    // 删成一批就拿掉一批，后面断网了也不会还显示着已经没了的。
                    let gone = Set(batch.filter { failures[$0.uri] == nil }.map(\.id))
                    actions.folders.allObjects.forEach { $0.remove(gone) }
                    stuck.merge(failures) { $1 }
                }
                actions.report("没能彻底删除", stuck)
            } catch {
                actions.report("没能清空回收站", error)
            }
            actions.isEmptyingTrash = false
            actions.revision += 1
        }
    }

    // MARK: 内部

    private func enqueue(_ work: @escaping @MainActor (FileActions) async -> Void) {
        // 先把等着的删除发出去，次序和用户点的一致。
        commitDeletion()
        append(work)
    }

    private func append(_ work: @escaping @MainActor (FileActions) async -> Void) {
        let previous = queue
        unfinished += 1
        queue = Task {
            await previous?.value
            await work(self)
            unfinished -= 1
        }
    }

    private func apply(
        to files: [RemoteFile], failure: String, ignoring: Set<Int> = [], reasons: [Int: String] = [:],
        _ request: ([CloudreveURI]) async throws -> BatchFailures
    ) async {
        let ids = Set(files.map(\.id))
        do {
            let failures = try await request(files.map(\.uri)).filter { !ignoring.contains($0.value) }
            let failed = Set(files.filter { failures[$0.uri] != nil }.map(\.id))
            // 先从各个列表里拿掉，再取消隐藏，中间不会闪回来。
            folders.allObjects.forEach { $0.remove(ids.subtracting(failed)) }
            report(failure, failures, reasons: reasons)
        } catch {
            report(failure, error)
        }
        hidden.subtract(ids)
        revision += 1
    }

    private func report(_ failure: String, _ error: any Error) {
        // 令牌失效会直接回到登录页，那里有说明。
        if error is CancellationError || error as? CloudreveError == .signedOut { return }
        notice = Notice(text: "\(failure)：\((error as? CloudreveError ?? .unreachable).userMessage)")
    }

    private func report(_ failure: String, _ failures: BatchFailures, reasons: [Int: String] = [:]) {
        guard let (uri, code) = failures.first else { return }
        let reason = reasons[code] ?? CloudreveError.server(code: code, message: "").userMessage
        // 回收站里的地址是一串编号，不拿来当名字。
        let name = uri.fileSystem == CloudreveURI.trash.fileSystem ? nil : uri.name
        let subject = failures.count > 1 ? " \(failures.count) 项" : name.map { "“\($0)”" } ?? ""
        notice = Notice(text: "\(failure)\(subject)：\(reason)")
    }
}

/// 正在哪个文件夹里多选、选了哪些。
@MainActor @Observable final class FileSelection {
    let folder: FolderModel
    var ids: Set<String> = []
    init(folder: FolderModel) { self.folder = folder }

    var files: [RemoteFile] { folder.files.filter { ids.contains($0.id) } }
}
