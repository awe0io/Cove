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

    /// 在这个文件夹和它的子文件夹里按名字搜，不分大小写，`*` 代表任意几个字。
    public func searching(_ name: String) -> CloudreveURI {
        CloudreveURI(fileSystem: fileSystem, user: user, path: path, query: ["name": name, "case_folding": "true"])
    }

    /// 列出这个文件夹和它的子文件夹里某一类的文件。服务器遇到 `category` 会忽略名字，所以两样不能一起搜。
    public func searching(_ category: SearchCategory) -> CloudreveURI {
        CloudreveURI(fileSystem: fileSystem, user: user, path: path, query: ["category": category.rawValue])
    }
}

/// 哪些后缀算哪一类由服务器定，管理员可以改。
public enum SearchCategory: String, CaseIterable, Sendable {
    case image, video, audio, document

    /// 按名字搜时服务器不能同时按类型筛，要自己在结果里挑。
    public func matches(_ file: RemoteFile) -> Bool {
        guard !file.isFolder else { return false }
        return switch file.fileKind {
        case .image: self == .image
        case .video: self == .video
        case .audio: self == .audio
        case .document, .spreadsheet, .presentation: self == .document
        case .archive, .other: false
        }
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
