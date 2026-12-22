import Foundation

/// 一条分享链接。名字和服务器上的文件一起变，文件进了回收站、过期、次数用完都算失效。
public struct SharedLink: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// 有密码的话已经带在地址里，打开就能看。
    public let url: URL
    public let isFolder: Bool
    public let createdAt: Date
    public let visits: Int
    public let downloads: Int
    public let password: String?
    public internal(set) var isExpired: Bool
    public internal(set) var terms: ShareTerms
    // 改链接时服务器会整个覆盖，所以原样带回去，免得冲掉网页上设的。
    let sharesView: Bool
    let showsReadme: Bool
    let note: String?

    enum CodingKeys: String, CodingKey {
        case id, name, url, visited, downloaded, password, expired, expires, note
        case sourceType = "source_type", createdAt = "created_at", remaining = "remain_downloads"
        case sharesView = "share_view", showsReadme = "show_readme"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try c.decode(URL.self, forKey: .url)
        isFolder = try c.decodeIfPresent(RemoteFile.Kind.self, forKey: .sourceType) == .folder
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        visits = try c.decodeIfPresent(Int.self, forKey: .visited) ?? 0
        downloads = try c.decodeIfPresent(Int.self, forKey: .downloaded) ?? 0
        password = try c.decodeIfPresent(String.self, forKey: .password).flatMap { $0.isEmpty ? nil : $0 }
        isExpired = try c.decodeIfPresent(Bool.self, forKey: .expired) ?? false
        terms = ShareTerms(
            expires: try c.decodeIfPresent(Date.self, forKey: .expires), downloads: try c.decodeIfPresent(Int.self, forKey: .remaining)
        )
        sharesView = try c.decodeIfPresent(Bool.self, forKey: .sharesView) ?? false
        showsReadme = try c.decodeIfPresent(Bool.self, forKey: .showsReadme) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// 不带密码的地址（`…/s/编号/密码` 去掉最后一段），打开时要另外输密码。
    public var urlWithoutPassword: URL {
        // 密码只有字母和数字，不会被转义，直接从末尾去掉。
        guard let password, url.absoluteString.hasSuffix("/\(password)") else { return url }
        return URL(string: String(url.absoluteString.dropLast(password.count + 1))) ?? url
    }

    public func with(_ terms: ShareTerms) -> SharedLink {
        var link = self
        link.terms = terms
        link.isExpired = terms.downloads == 0 || terms.expires.map { $0 <= .now } ?? false
        return link
    }
}

/// 到什么时候、还能下载几次。都是 nil 就是不限。
public struct ShareTerms: Hashable, Sendable {
    public var expires: Date?
    public var downloads: Int?
    public init(expires: Date? = nil, downloads: Int? = nil) { (self.expires, self.downloads) = (expires, downloads) }

    /// 服务器要的是“从现在起多少秒”，0 是永久，所以快到期的至少给 1 秒。
    func seconds(from now: Date) -> Int { expires.map { max(1, Int($0.timeIntervalSince(now).rounded())) } ?? 0 }

    /// 次数也一样，0 是不限。用完了的不能因为改有效期就变成不限，至少给 1 次。
    var limit: Int { downloads.map { max(1, $0) } ?? 0 }
}

public enum SharePassword {
    /// 服务器只收英文字母和数字，最长 32 位。
    public static func isValid(_ text: String) -> Bool {
        (1...32).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    /// 去掉了容易看混的 0、o、1、l、i。
    public static func random() -> String { String((0..<6).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! }) }
}

public struct SharedLinkPage: Decodable, Sendable {
    public let links: [SharedLink]
    public let next: PageCursor?

    enum CodingKeys: String, CodingKey { case shares, pagination }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        links = try c.decodeIfPresent([SharedLink].self, forKey: .shares) ?? []
        next = try c.decodeIfPresent(FileListing.Pagination.self, forKey: .pagination)?.next
    }
}

extension CloudreveClient {
    /// 建一条新链接，返回地址。同一个文件可以有好几条。密码只能在这时定，之后改不了（4.6.0、4.20.0 实测）。
    public func share(_ uri: CloudreveURI, password: String?, terms: ShareTerms, now: Date = .now) async throws -> URL {
        try await value("PUT", "/share", body: ShareBody(
            uri: uri, is_private: password != nil, password: password ?? "", downloads: terms.limit, expire: terms.seconds(from: now),
            share_view: false, show_readme: false, note: nil
        ))
    }

    /// 改有效期和次数，地址不变。`source` 是被分享的那个文件，对不上服务器会拒绝。
    public func update(_ link: SharedLink, source: CloudreveURI, terms: ShareTerms, now: Date = .now) async throws {
        try await perform("POST", "/share/\(link.id)", body: ShareBody(
            uri: source, is_private: link.password != nil, password: link.password ?? "", downloads: terms.limit,
            expire: terms.seconds(from: now), share_view: link.sharesView, show_readme: link.showsReadme, note: link.note
        ))
    }

    /// 取消分享，链接马上打不开。
    public func unshare(_ link: SharedLink) async throws { try await perform("DELETE", "/share/\(link.id)") }

    /// 我分享过的，新的在前，失效的也在里面。
    public func sharedLinks(cursor: PageCursor? = nil) async throws -> SharedLinkPage {
        var query = [("page_size", "50"), ("order_by", "id"), ("order_direction", "desc")]
        if case .token(let token) = cursor { query.append(("next_page_token", token)) }
        return try await value("GET", "/share", query: query)
    }

    /// 这个文件已经有的链接。
    public func sharedLinks(of uri: CloudreveURI) async throws -> [SharedLink] {
        struct Info: Decodable { let extended_info: Extended? }
        struct Extended: Decodable { let shares: [SharedLink]? }
        let info: Info = try await value("GET", "/file/info", query: [("uri", uri.string), ("extended", "true")])
        return info.extended_info?.shares ?? []
    }

    /// 链接分享的是哪个文件。失效的链接问不出来，会抛 404。
    public func source(of link: SharedLink) async throws -> CloudreveURI {
        struct Info: Decodable { let name: String; let source_uri: CloudreveURI }
        // 有密码的，自己的链接也要带上密码才肯说。
        let info: Info = try await value(
            "GET", "/share/info/\(link.id)", query: [("owner_extended", "true"), ("password", link.password ?? "")]
        )
        // 分享单个文件时，给的是它所在的文件夹。
        return link.isFolder ? info.source_uri : info.source_uri.appending(info.name)
    }

    private struct ShareBody: Encodable {
        let uri: CloudreveURI
        let is_private: Bool
        let password: String
        let downloads: Int
        let expire: Int
        let share_view: Bool
        let show_readme: Bool
        let note: String?
    }
}
