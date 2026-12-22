import Foundation

/// Cloudreve 定位文件用的地址：`cloudreve://my/照片/a.jpg`。路径按段存解码后的名字，比较时不受转义写法影响。
public struct CloudreveURI: Hashable, Sendable {
    public var user: String?
    public var fileSystem: String
    public var path: [String]
    public var query: [String: String]

    public init(fileSystem: String, user: String? = nil, path: [String] = [], query: [String: String] = [:]) {
        self.fileSystem = fileSystem
        self.user = user
        self.path = path
        self.query = query
    }

    public static let my = CloudreveURI(fileSystem: "my")
    public static let trash = CloudreveURI(fileSystem: "trash")

    public init?(_ string: String) {
        let prefix = "cloudreve://"
        guard string.hasPrefix(prefix) else { return nil }
        let parts = string.dropFirst(prefix.count).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let segments = parts[0].split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let authority = segments.first, !parts[0].hasPrefix("/") else { return nil }

        if let at = authority.lastIndex(of: "@") {
            // 分享的密码（`id:密码@share`）原样留在 user 里。
            user = String(authority[..<at])
            fileSystem = String(authority[authority.index(after: at)...])
        } else {
            user = nil
            fileSystem = authority
        }
        guard !fileSystem.isEmpty else { return nil }

        var decoded: [String] = []
        for segment in segments.dropFirst() {
            guard let name = segment.removingPercentEncoding else { return nil }
            decoded.append(name)
        }
        path = decoded

        var items: [String: String] = [:]
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let keyValue = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let key = String(keyValue[0]).removingPercentEncoding else { return nil }
                items[key] = keyValue.count == 2 ? String(keyValue[1]).removingPercentEncoding ?? "" : ""
            }
        }
        query = items
    }

    public var string: String {
        var result = "cloudreve://"
        if let user { result += "\(user)@" }
        result += fileSystem
        result += path.map { "/" + PercentCoding.encode($0) }.joined()
        if !query.isEmpty {
            result += "?" + PercentCoding.query(query.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        }
        return result
    }

    public var name: String? { path.last }

    public var parent: CloudreveURI? {
        guard !path.isEmpty else { return nil }
        return CloudreveURI(fileSystem: fileSystem, user: user, path: Array(path.dropLast()))
    }

    public func appending(_ name: String) -> CloudreveURI {
        CloudreveURI(fileSystem: fileSystem, user: user, path: path + [name])
    }

    /// 在这个文件夹里按名字搜，不分大小写。`category` 会让服务器忽略其他条件，所以不和它一起用。
    public func searching(_ name: String) -> CloudreveURI {
        CloudreveURI(fileSystem: fileSystem, user: user, path: path, query: ["name": name, "case_folding": "true"])
    }
}

extension CloudreveURI: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let uri = CloudreveURI(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不是 Cloudreve 地址")
        }
        self = uri
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}
