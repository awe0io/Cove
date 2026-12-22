import Foundation

/// 批量操作里没成的那几个：地址 → 错误码。其余的已经生效。
public typealias BatchFailures = [CloudreveURI: Int]

extension CloudreveClient {
    /// 重名时抛 40004，不会悄悄返回已有的那个。
    public func createFolder(_ uri: CloudreveURI) async throws -> RemoteFile {
        struct Body: Encodable { let uri: CloudreveURI; let type = "folder"; let err_on_conflict = true }
        return try await value("POST", "/file/create", body: Body(uri: uri))
    }

    public func rename(_ uri: CloudreveURI, to name: String) async throws -> RemoteFile {
        struct Body: Encodable { let uri: CloudreveURI; let new_name: String }
        return try await value("POST", "/file/rename", body: Body(uri: uri, new_name: name))
    }

    /// 目标里有一个重名，整批都不会动，直接抛 40004（4.6.0、4.20.0 实测）。
    public func move(_ uris: [CloudreveURI], to folder: CloudreveURI, copying: Bool = false) async throws -> BatchFailures {
        struct Body: Encodable { let uris: [CloudreveURI]; let dst: CloudreveURI; let copy: Bool }
        return try await batch("POST", "/file/move", body: Body(uris: uris, dst: folder, copy: copying))
    }

    /// 移进回收站。
    public func delete(_ uris: [CloudreveURI]) async throws -> BatchFailures {
        try await batch("DELETE", "/file", body: URIs(uris: uris))
    }

    /// 从回收站放回原来的位置。原来的文件夹没了是 40016，那里有了同名的是 40004。
    public func restore(_ uris: [CloudreveURI]) async throws -> BatchFailures {
        try await batch("POST", "/file/restore", body: URIs(uris: uris))
    }

    /// 从回收站里彻底删除，找不回来。只收回收站里的地址，免得误传别处的文件直接删没了。
    public func purge(_ uris: [CloudreveURI]) async throws -> BatchFailures {
        struct Body: Encodable { let uris: [CloudreveURI]; let skip_soft_delete = true }
        guard uris.allSatisfy({ $0.fileSystem == CloudreveURI.trash.fileSystem }) else {
            throw CloudreveError.server(code: 403, message: "")
        }
        return try await batch("DELETE", "/file", body: Body(uris: uris))
    }

    private struct URIs: Encodable { let uris: [CloudreveURI] }

    private func batch(_ method: String, _ path: String, body: some Encodable) async throws -> BatchFailures {
        do {
            try await perform(method, path, body: body)
            return [:]
        } catch CloudreveError.server(let code, let message, let failures) where !failures.isEmpty {
            // 有一个地址认不出来就说不清是哪个没成，当整批出错处理。
            var result = BatchFailures()
            for (text, reason) in failures {
                guard let uri = CloudreveURI(text) else {
                    throw CloudreveError.server(code: code, message: message, failures: failures)
                }
                result[uri] = reason
            }
            return result
        }
    }
}

public enum FileName {
    public enum Problem: Error, Hashable, Sendable { case empty, tooLong, reserved, illegalCharacter(Character) }

    /// 服务器的规则：不超过 255 个字节，不含 `\ / : * ? " < > |`，不能是 `.` 和 `..`。
    /// 管理员另外设的限制（后缀、正则）只有服务器知道。
    public static func problem(in name: String) -> Problem? {
        if name.isEmpty { return .empty }
        if name == "." || name == ".." { return .reserved }
        if let character = name.first(where: { #"\/:*?"<>|"#.contains($0) }) { return .illegalCharacter(character) }
        return name.utf8.count > 255 ? .tooLong : nil
    }
}

extension RemoteFile {
    /// 回收站里的文件原来在哪。
    public var originalURI: CloudreveURI? { metadata?["sys:restore_uri"].flatMap { CloudreveURI($0) } }

    /// 回收站到这个时间自动清掉它。
    public var expiresAt: Date? {
        metadata?["sys:expected_collect_time"].flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) }
    }
}
