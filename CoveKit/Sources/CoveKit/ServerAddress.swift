import Foundation

/// 用户填的服务器地址，只留来源（协议、主机、端口）。
public struct ServerAddress: Hashable, Sendable, Codable {
    public enum Problem: Error, Equatable, Sendable {
        case empty
        case malformed
        /// 公网上的 http：密码和文件都会明文传，不允许。
        case insecureRemote
    }

    public let url: URL

    public init(_ input: String) throws(Problem) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil,
              host == "localhost" || host.contains(".") || host.contains(":")
        else { throw .malformed }
        if scheme == "http", !Self.isLocal(host) { throw .insecureRemote }

        // 从浏览器粘贴来的 `/home`、`/session/signin` 之类都不要。
        var clean = URLComponents()
        clean.scheme = scheme
        clean.host = host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = parts.port, port != defaultPort { clean.port = port }
        guard let url = clean.url else { throw .malformed }
        self.url = url
    }

    public var isEncrypted: Bool { url.scheme == "https" }

    /// 给人看的样子：https 不写协议。
    public var display: String {
        isEncrypted ? String(url.absoluteString.dropFirst("https://".count)) : url.absoluteString
    }

    func endpoint(_ path: String, query: [(String, String)] = []) -> URL? {
        var text = url.absoluteString + "/api/v4" + path
        if !query.isEmpty { text += "?" + PercentCoding.query(query) }
        return URL(string: text)
    }

    /// 账号令牌只发给这个来源。
    public func isSameOrigin(_ other: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return other.scheme?.lowercased() == url.scheme && other.host?.lowercased() == url.host && port(other) == port(url)
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" { return true }
        if host.contains(":") { return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = labels.compactMap { UInt8($0) }
        // 四段都得是数字：`10.example.com` 不算局域网。
        guard labels.count == 4, octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): return true
        default: return false
        }
    }
}

/// 服务器版本，`4.6.0-pro` 这种后缀不参与比较。
public struct ServerVersion: Comparable, Sendable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int
    public let isPro: Bool

    public static let minimum = ServerVersion(4, 6, 0)

    public init(_ major: Int, _ minor: Int, _ patch: Int, isPro: Bool = false) {
        (self.major, self.minor, self.patch, self.isPro) = (major, minor, patch, isPro)
    }

    public init?(_ text: String) {
        let halves = text.split(separator: "-", maxSplits: 1)
        guard let core = halves.first else { return nil }
        let numbers = core.split(separator: ".").map { Int($0) }
        guard numbers.count == 3, let major = numbers[0], let minor = numbers[1], let patch = numbers[2] else { return nil }
        self.init(major, minor, patch, isPro: halves.count == 2 && halves[1].lowercased().hasPrefix("pro"))
    }

    public static func < (a: Self, b: Self) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
    public static func == (a: Self, b: Self) -> Bool { (a.major, a.minor, a.patch) == (b.major, b.minor, b.patch) }
    public var description: String { "\(major).\(minor).\(patch)" }

    public var isSupported: Bool { self >= .minimum }
    /// 有这个版本不代表管理员开了，用的时候还要能退回轮询。
    public var mayHaveFileEvents: Bool { self >= ServerVersion(4, 11, 0) }
}
