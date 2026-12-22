import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 服务器给的上传会话。要存到本机，App 重新打开后接着传。
public struct UploadSession: Codable, Hashable, Sendable {
    /// 块往哪里传、传完怎么收尾。
    public enum Route: Sendable { case local, remote, s3, cos, oss }

    public let id: String
    public let chunkSize: Int64
    public let expires: Int64
    public let uploadURLs: [String]?
    public let credential: String?
    public let completeURL: String?
    public let callbackSecret: String?
    public let policy: StoragePolicy

    enum CodingKeys: String, CodingKey {
        case id = "session_id", chunkSize = "chunk_size", expires, credential, completeURL
        case uploadURLs = "upload_urls", callbackSecret = "callback_secret", policy = "storage_policy"
    }

    /// nil 是还不支持的存储。
    public var route: Route? {
        if policy.relay == true { return .local }
        return switch policy.type {
        case "local": .local
        case "remote": .remote
        case "s3": .s3
        case "cos": .cos
        case "oss": .oss
        default: nil
        }
    }

    /// 离过期不到 5 分钟就当过期，免得传到一半失效。
    public func isExpired(now: Date = .now) -> Bool { TimeInterval(expires) - now.timeIntervalSince1970 < 300 }

    /// 每一块在文件里的范围。空文件也要传一个空块；`chunkSize` 为 0 是整个一次传完。
    public func chunks(of size: Int64) -> [Range<Int64>] {
        guard chunkSize > 0, size > 0 else { return [0..<size] }
        return stride(from: 0, to: size, by: Int64.Stride(chunkSize)).map { $0..<min($0 + chunkSize, size) }
    }
}

/// 一块传完以后怎么办。
public enum ChunkOutcome: Equatable, Sendable {
    case done(etag: String?)
    /// 令牌失效、会话没了、签名过期：服务器分不清楚，要逐个排查。
    case needsCheck
    /// 一时的故障，等等再传这一块。
    case retry
    case rejected(CloudreveError)

    public static func of(_ route: UploadSession.Route, status: Int, etag: String?, body: Data) -> ChunkOutcome {
        switch route {
        case .local, .remote:
            guard let head = try? JSONDecoder().decode(EnvelopeHead.self, from: body) else {
                // 反向代理限制了请求大小，再传多少次也一样。
                return status == 413 ? .rejected(.server(code: 413, message: "")) : .retry
            }
            switch head.code {
            case 0: return .done(etag: nil)
            case 401, 40011: return .needsCheck
            default: return .rejected(head.error)
            }
        case .s3, .cos, .oss:
            switch status {
            case 200..<300:
                // 收尾要报每一块的 ETag，没有就收不了尾。
                if route != .oss, etag == nil { return .rejected(.storage(code: "NoETag")) }
                return .done(etag: etag)
            case 403, 404: return .needsCheck
            case 408, 429, 500...: return .retry
            default: return .rejected(.storage(code: StorageXML.errorCode(in: body) ?? String(status)))
            }
        }
    }
}

extension CloudreveClient {
    /// `overwriting` 时传成已有文件的新版本；否则重名抛 40004。
    /// `policyID` 一定要给：4.6.0 不接受空值。
    public func createUpload(
        to uri: CloudreveURI, size: Int64, lastModified: Date?, policyID: String, overwriting: Bool
    ) async throws -> UploadSession {
        struct Body: Encodable {
            let uri: CloudreveURI, size: Int64, policy_id: String
            let last_modified: Int64?, entity_type: String?
        }
        let session: UploadSession = try await value("PUT", "/file/upload", body: Body(
            uri: uri, size: size, policy_id: policyID,
            last_modified: lastModified.map { Int64($0.timeIntervalSince1970 * 1000) },
            entity_type: overwriting ? "version" : nil
        ))
        guard session.route != nil else {
            try? await cancelUpload(session, of: uri)
            throw CloudreveError.unsupportedStorage(session.policy.type)
        }
        return session
    }

    /// 取消并清掉占位；覆盖上传时旧文件还在（实测）。
    public func cancelUpload(_ session: UploadSession, of uri: CloudreveURI) async throws {
        struct Body: Encodable { let id: String; let uri: CloudreveURI }
        try await perform("DELETE", "/file/upload", body: Body(id: session.id, uri: uri))
    }

    public func info(_ uri: CloudreveURI) async throws -> RemoteFile {
        try await value("GET", "/file/info", query: [("uri", uri.string)])
    }

    /// 传一块的请求，内容另给。只有传给用户那台服务器时才带账号令牌。
    public func chunkRequest(_ session: UploadSession, index: Int, accessToken: String) throws -> URLRequest {
        let url: URL?
        switch session.route {
        case .local: url = server.endpoint("/file/upload/\(session.id)/\(index)")
        case .remote:
            url = session.uploadURLs?.first.flatMap { URL(string: $0) }?.appending(queryItems: [URLQueryItem(name: "chunk", value: String(index))])
        case .s3, .cos, .oss:
            url = session.uploadURLs.flatMap { $0.indices.contains(index) ? URL(string: $0[index]) : nil }
        case nil: throw CloudreveError.unsupportedStorage(session.policy.type)
        }
        guard let url else { throw CloudreveError.invalidResponse(status: 200) }
        var request = URLRequest(url: url)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        switch session.route {
        case .local:
            request.httpMethod = "POST"
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        case .remote:
            request.httpMethod = "POST"
            request.setValue(session.credential, forHTTPHeaderField: "Authorization")
        default:
            request.httpMethod = "PUT"
        }
        return request
    }

    /// 块都传完后：对象存储要先合并，再告诉 Cloudreve。本机和从机收到最后一块就自己收尾了。
    public func finishUpload(_ session: UploadSession, etags: [Int: String]) async throws {
        let type: String
        switch session.route {
        case .local, .remote, nil: return
        case .s3: type = "s3"
        case .cos: type = "cos"
        case .oss: type = "oss"
        }
        guard let url = session.completeURL.flatMap({ URL(string: $0) }) else { throw CloudreveError.invalidResponse(status: 200) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data()
        switch type {
        case "oss":
            request.setValue("yes", forHTTPHeaderField: "x-oss-complete-all")
            request.setValue("true", forHTTPHeaderField: "x-oss-forbid-overwrite")
        case "cos":
            request.setValue("true", forHTTPHeaderField: "x-cos-forbid-overwrite")
            fallthrough
        default:
            request.httpBody = Data(StorageXML.parts(etags).utf8)
        }
        let reply = try await transport.send(request)
        // 200 里也可能装着错误 XML。合并过一次、没收到回答又来一次时是 NoSuchUpload，接着往下走，最后核对文件。
        if let code = StorageXML.errorCode(in: reply.body), code != "NoSuchUpload" { throw CloudreveError.storage(code: code) }
        guard (200..<300).contains(reply.status) || reply.status == 404 else { throw CloudreveError.storage(code: String(reply.status)) }
        guard type != "oss" else { return }
        try await perform("GET", "/callback/\(type)/\(session.id)/\(session.callbackSecret ?? "")")
    }

    /// 传完了就给出那个文件，还没有是 nil。`replacing` 是覆盖前的版本编号：
    /// 新旧大小一样时，只看大小会把旧文件当成传完了。
    public func uploadedFile(_ uri: CloudreveURI, size: Int64, replacing: String?) async throws -> RemoteFile? {
        do {
            let file = try await info(uri)
            guard !file.isUploading, file.size == size else { return nil }
            return replacing != nil && file.primaryEntity == replacing ? nil : file
        } catch let error as CloudreveError where error.code == 40016 || error.code == 404 {
            return nil
        }
    }
}

enum StorageXML {
    static func parts(_ etags: [Int: String]) -> String {
        let parts = etags.sorted { $0.key < $1.key }.map { index, etag in
            let safe = etag.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            return "<Part><PartNumber>\(index + 1)</PartNumber><ETag>\(safe)</ETag></Part>"
        }
        return "<CompleteMultipartUpload>\(parts.joined())</CompleteMultipartUpload>"
    }

    /// `<Error><Code>…</Code>` 里的那个词；不是错误就是 nil。
    static func errorCode(in body: Data) -> String? {
        let text = String(decoding: body.prefix(4096), as: UTF8.self)
        guard text.contains("<Error"), let start = text.range(of: "<Code>"),
              let end = text.range(of: "</Code>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }
}

extension FileName {
    /// `报告.pdf` → `报告 (1).pdf`。太长时缩短前面，留住后缀。
    public static func numbered(_ name: String, _ number: Int) -> String {
        var stem = name[...], suffix = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            stem = name[..<dot]
            suffix = String(name[dot...])
        }
        let tail = " (\(number))\(suffix)"
        while !stem.isEmpty, stem.utf8.count + tail.utf8.count > 255 { stem.removeLast() }
        return String(stem) + tail
    }
}
