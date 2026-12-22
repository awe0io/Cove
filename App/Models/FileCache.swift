import CoveKit
import Foundation
import ImageIO
import UIKit

/// 这个账号下载过的内容和缩略图，放在系统缓存目录：空间紧张时系统可以清掉，退出登录时整个删掉。
/// 按版本编号存，服务器上的文件换了内容不会拿到旧的。
@MainActor final class FileCache {
    private let client: CloudreveClient
    private let root: URL
    /// 签名地址用的：不带账号令牌，可以跟着跳到对象存储。
    private let session: URLSession
    private let images = NSCache<NSString, UIImage>()
    private var withoutThumbnail: Set<String> = []
    private let gate = Gate(limit: 6)
    private var isClosed = false

    init(client: CloudreveClient, userID: String) {
        self.client = client
        let name = "\(client.server.url.host() ?? "")-\(client.server.url.port ?? 0)-\(userID)"
        root = URL.cachesDirectory.appending(path: "Accounts/\(name)", directoryHint: .isDirectory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        images.countLimit = 400
        trimSoon()
    }

    /// 退出登录：停掉还在下的，删光。
    func close() {
        isClosed = true
        session.invalidateAndCancel()
        images.removeAllObjects()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: 文件内容

    /// 已经在手机上的那份。
    func localContent(of file: RemoteFile) -> URL? {
        let url = location(of: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // 记一下刚用过，清理时先清很久没看的。
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
        return url
    }

    /// 没有就下载。任务取消时下载也停。
    func content(of file: RemoteFile, started: @escaping @MainActor @Sendable (Progress) -> Void) async throws -> URL {
        if let url = localContent(of: file) { return url }
        let destination = location(of: file)
        if file.size == 0 {
            try place(nil, at: destination)
            return destination
        }
        try requireSpace(for: file.size)
        let signed = try await client.contentURL(of: file)
        let watcher = TaskWatcher { progress in Task { await started(progress) } }
        let (temporary, response): (URL, URLResponse)
        do { (temporary, response) = try await session.download(from: signed.url, delegate: watcher) } catch { throw problem(error, at: signed.url) }
        defer { try? FileManager.default.removeItem(at: temporary) }

        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4096) ?? Data()
        let received = Int64(try handle.seekToEnd())
        try CloudreveClient.check(status: (response as? HTTPURLResponse)?.statusCode ?? 0, received: received, head: head, for: file)
        try place(temporary, at: destination)
        trimSoon()
        return destination
    }

    private func location(of file: RemoteFile) -> URL {
        root.appending(path: "Files/\(key(file))", directoryHint: .isDirectory).appending(path: file.name, directoryHint: .notDirectory)
    }

    private func key(_ file: RemoteFile) -> String {
        file.primaryEntity ?? "\(file.id)-\(Int(file.updatedAt.timeIntervalSince1970))"
    }

    private func place(_ source: URL?, at destination: URL) throws {
        // 退出登录后才下完的不留。
        guard !isClosed else { throw CancellationError() }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        if let source { try FileManager.default.moveItem(at: source, to: destination) } else { try Data().write(to: destination) }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: destination.path)
    }

    private func requireSpace(for size: Int64) throws {
        let values = try? URL.cachesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free < size else { return }
        throw CloudreveError.notEnoughSpace(missing: size - free)
    }

    private func problem(_ error: any Error, at url: URL) -> any Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        guard error is URLError, !client.server.isSameOrigin(url) else { return CloudreveError.unreachable }
        return CloudreveError.contentUnreachable(host: url.host() ?? "")
    }

    // MARK: 缩略图

    /// 内存里有的直接给，列表滚回来不闪。
    func readyThumbnail(of file: RemoteFile) -> UIImage? { images.object(forKey: key(file) as NSString) }

    func thumbnail(of file: RemoteFile) async -> UIImage? {
        let key = key(file)
        if let image = readyThumbnail(of: file) { return image }
        guard file.mayHaveThumbnail, !withoutThumbnail.contains(key) else { return nil }
        let stored = root.appending(path: "Thumbnails/\(key)", directoryHint: .notDirectory)
        if let image = await Task.detached(operation: { (try? Data(contentsOf: stored)).flatMap { ImageDecoder.decode($0, maxPixels: 400) } }).value {
            images.setObject(image, forKey: key as NSString)
            return image
        }

        await gate.enter()
        defer { gate.leave() }
        guard !Task.isCancelled, !isClosed else { return nil }
        do {
            let signed = try await client.thumbnailURL(of: file)
            let (data, response) = try await session.data(from: signed.url)
            // 429、503 这类是一时的，下次滑到再试；回了 200 却不是图片才算做不出来。
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard let image = await Task.detached(operation: { ImageDecoder.decode(data, maxPixels: 400) }).value else {
                withoutThumbnail.insert(key)
                return nil
            }
            guard !isClosed else { return nil }
            images.setObject(image, forKey: key as NSString)
            try? FileManager.default.createDirectory(at: stored.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: stored, options: .atomic)
            return image
        } catch {
            // 服务器说做不出来的这次打开就不再要；断网、取消的以后还要试。
            if (error as? CloudreveError)?.code != nil { withoutThumbnail.insert(key) }
            return nil
        }
    }

    private func trimSoon() {
        let files = root.appending(path: "Files", directoryHint: .isDirectory)
        Task.detached(priority: .background) { Self.trim(files, to: 1_000_000_000) }
    }

    /// 超出上限时从最久没用的删起。10 分钟内用过的不动，可能正在看、正在发送。
    private nonisolated static func trim(_ folder: URL, to limit: Int) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        var files: [(url: URL, date: Date, size: Int)] = []
        while let url = all.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            files.append((url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0))
        }
        var total = files.reduce(0) { $0 + $1.size }
        let recent = Date.now.addingTimeInterval(-600)
        for file in files.sorted(by: { $0.date < $1.date }) where total > limit && file.date < recent {
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
            total -= file.size
        }
    }
}

/// 系统建好下载任务时把进度交出来。
private final class TaskWatcher: NSObject, URLSessionTaskDelegate {
    private let started: @Sendable (Progress) -> Void
    init(started: @escaping @Sendable (Progress) -> Void) { self.started = started }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { started(task.progress) }
}

/// 同时最多放几个进去，其余排队。
@MainActor private final class Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { free = limit }

    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

enum ImageDecoder {
    /// 只有一帧、ImageIO 读得出的静态图。动图和 SVG 交给快速查看。
    static func isStill(_ url: URL) -> Bool {
        CGImageSourceCreateWithURL(url as CFURL, nil).map { CGImageSourceGetCount($0) == 1 } ?? false
    }

    /// 按方向转好，最长边缩到 `maxPixels`，几千万像素的原图也不会撑爆内存。
    static func decode(_ url: URL, maxPixels: Int) -> UIImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { decode($0, maxPixels) }
    }

    static func decode(_ data: Data, maxPixels: Int) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { decode($0, maxPixels) }
    }

    private static func decode(_ source: CGImageSource, _ maxPixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
