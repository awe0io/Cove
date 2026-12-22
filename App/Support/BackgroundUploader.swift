import CoveKit
import Foundation

/// 传块用的系统后台会话：App 切走、被系统收回后照样传，传完再把 App 叫起来。
/// 系统只允许一个同名的会话，所以整个 App 共用一个。
final class BackgroundUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let identifier = "io.awe0.cove.uploads"
    static let shared = BackgroundUploader()

    struct Reply: Sendable {
        let status: Int
        let etag: String?
        let body: Data
    }

    private let lock = NSLock()
    private var waiting: [String: CheckedContinuation<Reply, any Error>] = [:]
    /// App 没在运行时传完的，等着来领。没传成的不留，重传就是。
    private var unclaimed: [String: Reply] = [:]
    private var dropped: Set<String> = []
    private var bodies: [Int: Data] = [:]
    private var progress: (@Sendable (String, Int64) -> Void)?
    private var session: URLSession!

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 86_400
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func onProgress(_ handler: @escaping @Sendable (_ key: String, _ sent: Int64) -> Void) {
        lock.withLock { progress = handler }
    }

    /// 传一个文件。同一个 `key` 上次已经传完就直接给结果，还在传就接着等，不重复传。
    func send(_ request: URLRequest, file: URL, key: String) async throws -> Reply {
        let done = lock.withLock { () -> Reply? in
            dropped.remove(key)
            return unclaimed.removeValue(forKey: key)
        }
        if let done { return done }
        let running = await session.allTasks.first { $0.taskDescription == key && $0.state != .completed && $0.state != .canceling }
        let task = running ?? session.uploadTask(with: request, fromFile: file)
        task.taskDescription = key
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // 查任务的那一下它可能刚好结束，没人接的结果先存在了 unclaimed 或 dropped 里。
                let ready = lock.withLock { () -> Result<Reply, any Error>? in
                    if let reply = unclaimed.removeValue(forKey: key) { return .success(reply) }
                    if dropped.remove(key) != nil { return .failure(CloudreveError.unreachable) }
                    waiting[key] = continuation
                    return nil
                }
                if let ready { return continuation.resume(with: ready) }
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// 退出登录时全停掉。
    func cancelAll() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
        lock.withLock { unclaimed.removeAll() }
    }

    // MARK: 系统回调

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard let key = task.taskDescription else { return }
        let report = lock.withLock { progress }
        report?(key, totalBytesSent)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { bodies[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let key = task.taskDescription else { return }
        let response = task.response as? HTTPURLResponse
        let (continuation, body) = lock.withLock { (waiting.removeValue(forKey: key), bodies.removeValue(forKey: task.taskIdentifier) ?? Data()) }
        if error == nil, let response {
            let reply = Reply(status: response.statusCode, etag: response.value(forHTTPHeaderField: "ETag"), body: body)
            if let continuation { continuation.resume(returning: reply) } else { lock.withLock { unclaimed[key] = reply } }
            return
        }
        guard let continuation else { return lock.withLock { _ = dropped.insert(key) } }
        let isCancelled = (error as? URLError)?.code == .cancelled
        continuation.resume(throwing: isCancelled ? CancellationError() : CloudreveError.unreachable)
    }
}
