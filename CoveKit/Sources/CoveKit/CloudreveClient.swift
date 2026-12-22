import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct CloudreveClient: Sendable {
    public let server: ServerAddress
    let transport: any HTTPTransport
    private let session: TokenSession?

    public init(server: ServerAddress, transport: any HTTPTransport = URLSessionTransport(), session: TokenSession? = nil) {
        self.server = server
        self.transport = transport
        self.session = session
    }

    public func authenticated(by session: TokenSession) -> CloudreveClient {
        CloudreveClient(server: server, transport: transport, session: session)
    }

    // MARK: 站点和登录

    public func site() async throws -> SiteInfo {
        struct Basic: Decodable { let title: String?; let captcha_type: String? }
        struct Login: Decodable { let login_captcha: Bool? }
        let text: String = try await value("GET", "/site/ping")
        guard let version = ServerVersion(text) else { throw CloudreveError.invalidResponse(status: 200) }
        async let basic: Basic = value("GET", "/site/config/basic")
        async let login: Login = value("GET", "/site/config/login")
        let (site, rules) = try await (basic, login)
        let captcha: SiteInfo.Captcha = switch (rules.login_captcha ?? false, site.captcha_type ?? "normal") {
        case (false, _): .none
        case (true, "normal"), (true, "tcaptcha"): .image
        case (true, let type): .unsupported(type)
        }
        return SiteInfo(version: version, title: site.title ?? "Cloudreve", captcha: captcha)
    }

    public func captcha() async throws -> CaptchaImage {
        struct Response: Decodable { let ticket: String; let image: String }
        let response: Response = try await value("GET", "/site/captcha")
        let base64 = response.image.split(separator: ",", maxSplits: 1).last.map(String.init) ?? ""
        guard let data = Data(base64Encoded: base64) else { throw CloudreveError.invalidResponse(status: 200) }
        return CaptchaImage(ticket: response.ticket, imageData: data)
    }

    public func signIn(email: String, password: String, captcha: CaptchaAnswer? = nil) async throws -> SignInOutcome {
        var body = ["email": email, "password": password]
        if let captcha {
            body["ticket"] = captcha.ticket
            body["captcha"] = captcha.text
        }
        let reply = try await reply("POST", "/session/token", body: try JSONEncoder().encode(body))
        let head = try head(of: reply)
        // 203 是“还差一步”：密码对了，等两步验证码。
        if head.code == 203 { return .needsOneTimeCode(session: try decode(reply)) }
        guard head.code == 0 else { throw head.error }
        return .signedIn(try decode(reply))
    }

    public func signIn(oneTimeCode: String, session: String) async throws -> SignedInAccount {
        try await value("POST", "/session/token/2fa", body: ["otp": oneTimeCode, "session_id": session])
    }

    public func refresh(_ refreshToken: String) async throws -> TokenPair {
        try await value("POST", "/session/token/refresh", body: ["refresh_token": refreshToken])
    }

    /// 让服务器作废这台设备的令牌。
    public func signOut(refreshToken: String) async throws {
        try await perform("DELETE", "/session/token", body: ["refresh_token": refreshToken])
    }

    // MARK: 账号

    public func me() async throws -> User { try await value("GET", "/user/me") }
    public func capacity() async throws -> Capacity { try await value("GET", "/user/capacity") }

    // MARK: 文件

    public func list(
        _ uri: CloudreveURI, cursor: PageCursor? = nil, pageSize: Int = 100, order: FileOrder? = nil
    ) async throws -> FileListing {
        var query = [("uri", uri.string), ("page_size", String(pageSize))]
        switch cursor {
        case .token(let token): query.append(("next_page_token", token))
        case .page(let page): query.append(("page", String(page)))
        case nil: break
        }
        if let order {
            query.append(("order_by", order.key.rawValue))
            query.append(("order_direction", order.ascending ? "asc" : "desc"))
        }
        let reply = try await reply("GET", "/file", query: query)
        // 管理员开了“流式搜索”时，搜索结果一段一段用事件流回来，最后一段是分页信息。
        guard reply.contentType.lowercased().hasPrefix("text/event-stream") else {
            let head = try head(of: reply)
            guard head.code == 0 else { throw head.error }
            return try decode(reply)
        }
        return try Self.listing(fromEvents: String(decoding: reply.body, as: UTF8.self))
    }

    static func listing(fromEvents text: String) throws -> FileListing {
        let decoder = CloudreveJSON.decoder()
        var files: [RemoteFile] = []
        var listing: FileListing?
        for event in ServerSentEvent.parse(text) {
            let data = Data(event.data.utf8)
            do {
                switch event.name {
                case "file": files += try decoder.decode([RemoteFile].self, from: data)
                case "list": listing = try decoder.decode(FileListing.self, from: data)
                default: break
                }
            } catch { throw CloudreveError.invalidResponse(status: 200) }
        }
        guard var listing else { throw CloudreveError.invalidResponse(status: 200) }
        var seen = Set<String>()
        listing.files = (files + listing.files).filter { seen.insert($0.id).inserted }
        return listing
    }

    // MARK: 令牌

    /// 后台传块自己拼请求，要单独拿令牌。快过期时会先换新的。
    public func accessToken() async throws -> String {
        guard let session else { throw CloudreveError.signedOut }
        return try await session.accessToken()
    }

    public func replaceAccessToken(_ rejected: String) async throws -> String {
        guard let session else { throw CloudreveError.signedOut }
        return try await session.replace(rejected)
    }

    // MARK: 请求

    func value<Value: Decodable>(
        _ method: String, _ path: String, query: [(String, String)] = [], body: (any Encodable)? = nil
    ) async throws -> Value {
        let reply = try await reply(method, path, query: query, body: body.map { try JSONEncoder().encode($0) })
        let head = try head(of: reply)
        guard head.code == 0 else { throw head.error }
        return try decode(reply)
    }

    func perform(_ method: String, _ path: String, body: (any Encodable)? = nil) async throws {
        let head = try head(of: try await reply(method, path, body: body.map { try JSONEncoder().encode($0) }))
        guard head.code == 0 else { throw head.error }
    }

    /// 发一次请求；登录过的带上令牌，服务器回 401 就换新令牌重试一次。
    private func reply(
        _ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil
    ) async throws -> HTTPReply {
        guard let url = server.endpoint(path, query: query) else { throw CloudreveError.invalidResponse(status: 0) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        guard let session else { return try await transport.send(request) }

        let token = try await session.accessToken()
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let first = try await transport.send(request)
        guard (try? head(of: first))?.code == 401 else { return first }
        let fresh = try await session.replace(token)
        request.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
        return try await transport.send(request)
    }

    private func head(of reply: HTTPReply) throws -> EnvelopeHead {
        do { return try CloudreveJSON.decoder().decode(EnvelopeHead.self, from: reply.body) }
        catch { throw CloudreveError.invalidResponse(status: reply.status) }
    }

    private func decode<Value: Decodable>(_ reply: HTTPReply) throws -> Value {
        do { return try CloudreveJSON.decoder().decode(EnvelopeBody<Value>.self, from: reply.body).data }
        catch { throw CloudreveError.invalidResponse(status: reply.status) }
    }
}
