import Foundation

/// 服务器用 base64 传的一组开关，每个字节从低位数起。
public struct Boolset: Hashable, Sendable, Codable {
    private let bytes: [UInt8]

    public init(base64: String) { bytes = Data(base64Encoded: base64).map(Array.init) ?? [] }

    public func contains(_ bit: Int) -> Bool {
        bytes.indices.contains(bit / 8) && bytes[bit / 8] >> UInt8(bit % 8) & 1 == 1
    }

    public init(from decoder: any Decoder) throws { self.init(base64: try decoder.singleValueContainer().decode(String.self)) }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Data(bytes).base64EncodedString())
    }
}

public enum FileCapability: Int, Sendable {
    case createFile = 0, renameFile = 1, uploadFile = 6, downloadFile = 7, listChildren = 9
    case generateThumb = 10, deleteFile = 14, lockFile = 15, softDelete = 16, restore = 17, share = 18, info = 19
    case versionControl = 20, enterFolder = 23
}

public struct RemoteFile: Decodable, Hashable, Sendable, Identifiable {
    public enum Kind: Int, Decodable, Sendable { case file = 0, folder = 1 }

    public let id: String
    public let kind: Kind
    public let name: String
    public let size: Int64
    public let createdAt: Date
    public let updatedAt: Date
    public let uri: CloudreveURI
    public let capability: Boolset?
    public let metadata: [String: String]?
    /// 当前版本的编号。续传下载时要带上它，免得换了版本还往旧文件后面接。
    public let primaryEntity: String?

    enum CodingKeys: String, CodingKey {
        case id, name, size, capability, metadata
        case kind = "type", uri = "path"
        case createdAt = "created_at", updatedAt = "updated_at", primaryEntity = "primary_entity"
    }

    public var isFolder: Bool { kind == .folder }
    /// 正在上传、还没传完的占位文件。
    public var isUploading: Bool { metadata?["sys:upload_session_id"] != nil }
    public func can(_ capability: FileCapability) -> Bool { self.capability?.contains(capability.rawValue) ?? false }
}

public struct StoragePolicy: Codable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let maxSize: Int64
    public let relay: Bool?
    public let chunkConcurrency: Int?

    enum CodingKeys: String, CodingKey {
        case id, type, relay
        case maxSize = "max_size", chunkConcurrency = "chunk_concurrency"
    }

    /// 一次能同时传几块。本机和从机必须是 1：旧版服务器一收到最后一块就当作传完，
    /// 前面的块还没到就会存成大小正确、内容残缺的文件（4.6.0 实测）。
    public var uploadConcurrency: Int {
        if relay == true || type == "local" || type == "remote" || type == "onedrive" { return 1 }
        return max(1, chunkConcurrency ?? 1)
    }
}

public struct FileListing: Decodable, Sendable {
    public struct Pagination: Decodable, Sendable {
        public let page: Int
        public let pageSize: Int
        public let totalItems: Int?
        public let nextToken: String?
        public let isCursor: Bool?

        enum CodingKeys: String, CodingKey {
            case page
            case pageSize = "page_size", totalItems = "total_items", nextToken = "next_token", isCursor = "is_cursor"
        }

        /// 下一页怎么取；没有下一页是 nil。服务器有游标、页码两种分页。
        public var next: PageCursor? {
            if isCursor == true { return nextToken.flatMap { $0.isEmpty ? nil : .token($0) } }
            guard let totalItems, pageSize > 0, (page + 1) * pageSize < totalItems else { return nil }
            return .page(page + 1)
        }
    }

    public internal(set) var files: [RemoteFile]
    public let parent: RemoteFile?
    public let pagination: Pagination
    public let storagePolicy: StoragePolicy?
    /// 取缩略图、下载地址时带上能快一点，5 分钟过期，没有也行。
    public let contextHint: String?

    enum CodingKeys: String, CodingKey {
        case files, parent, pagination
        case storagePolicy = "storage_policy", contextHint = "context_hint"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = try c.decodeIfPresent([RemoteFile].self, forKey: .files) ?? []
        // 回收站、分享列表的上级是个空壳，解不出来就当没有。
        parent = try? c.decodeIfPresent(RemoteFile.self, forKey: .parent)
        // 搜到一半文件夹被别处删了，服务器给的分页是 null，当作到头了。
        pagination = try c.decodeIfPresent(Pagination.self, forKey: .pagination)
            ?? Pagination(page: 0, pageSize: 0, totalItems: nil, nextToken: nil, isCursor: true)
        storagePolicy = try c.decodeIfPresent(StoragePolicy.self, forKey: .storagePolicy)
        contextHint = try c.decodeIfPresent(String.self, forKey: .contextHint)
    }
}

public enum PageCursor: Hashable, Sendable { case token(String), page(Int) }

public struct FileOrder: Hashable, Sendable, Codable {
    public enum Key: String, Sendable, Codable, CaseIterable { case name, size, updatedAt = "updated_at", createdAt = "created_at" }
    public var key: Key
    public var ascending: Bool
    public init(key: Key, ascending: Bool) { (self.key, self.ascending) = (key, ascending) }
}

public struct User: Codable, Hashable, Sendable {
    public let id: String
    public let email: String?
    public let nickname: String
}

public struct TokenPair: Codable, Hashable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let accessExpires: Date
    public let refreshExpires: Date

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token"
        case accessExpires = "access_expires", refreshExpires = "refresh_expires"
    }

    public init(accessToken: String, refreshToken: String, accessExpires: Date, refreshExpires: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accessExpires = accessExpires
        self.refreshExpires = refreshExpires
    }
}

public struct SignedInAccount: Decodable, Sendable {
    public let user: User
    public let token: TokenPair
}

public enum SignInOutcome: Sendable {
    case signedIn(SignedInAccount)
    /// 开了两步验证：拿这个会话编号去交 6 位验证码。
    case needsOneTimeCode(session: String)
}

public struct Capacity: Decodable, Hashable, Sendable {
    public let total: Int64
    public let used: Int64
}

public struct SiteInfo: Sendable {
    public enum Captcha: Hashable, Sendable { case none, image, unsupported(String) }
    public let version: ServerVersion
    public let title: String
    public let captcha: Captcha
}

public struct CaptchaImage: Sendable {
    public let ticket: String
    public let imageData: Data
}

public struct CaptchaAnswer: Sendable {
    public let ticket: String
    public let text: String
    public init(ticket: String, text: String) { (self.ticket, self.text) = (ticket, text) }
}
