import Foundation

/// 管一个账号的令牌。同一时间只刷新一次，别的请求等同一个结果。
/// 只有服务器明确说令牌不行才算退出登录，断网、超时都保持登录。
public actor TokenSession {
    public typealias Refresh = @Sendable (_ refreshToken: String) async throws -> TokenPair
    public typealias Changed = @Sendable (TokenPair?) async -> Void

    private var tokens: TokenPair?
    private var refreshing: (id: Int, task: Task<TokenPair, any Error>)?
    private var generation = 0
    private let refresh: Refresh
    private let changed: Changed

    /// - Parameter changed: 令牌换新时存起来；失效时收到 nil。主动退出（`end`）不通知。
    public init(_ tokens: TokenPair, refresh: @escaping Refresh, changed: @escaping Changed) {
        self.tokens = tokens
        self.refresh = refresh
        self.changed = changed
    }

    public func accessToken(now: Date = .now) async throws -> String {
        guard let tokens else { throw CloudreveError.signedOut }
        if tokens.accessExpires.timeIntervalSince(now) > 60 { return tokens.accessToken }
        return try await replace(tokens.accessToken)
    }

    /// 服务器不认 `rejected` 时换一个新的；别的请求已经换过了就直接用新的。
    public func replace(_ rejected: String) async throws -> String {
        guard let tokens else { throw CloudreveError.signedOut }
        guard tokens.accessToken == rejected else { return tokens.accessToken }

        let current: (id: Int, task: Task<TokenPair, any Error>)
        if let refreshing {
            current = refreshing
        } else {
            generation += 1
            let refresh = refresh
            current = (generation, Task { try await refresh(tokens.refreshToken) })
            refreshing = current
        }

        let result = await current.task.result
        // 等的时候可能已经退出登录，旧结果不能把登录状态写回来。
        guard self.tokens != nil else { throw CloudreveError.signedOut }
        // 第一个醒来的负责收尾，后面的直接用结果。
        let isFirst = refreshing?.id == current.id
        if isFirst { refreshing = nil }

        switch result {
        case .success(let new):
            if isFirst {
                self.tokens = new
                await changed(new)
            }
            return new.accessToken
        case .failure(let error as CloudreveError) where error == .signedOut || [401, 40020].contains(error.code):
            if isFirst {
                self.tokens = nil
                await changed(nil)
            }
            throw CloudreveError.signedOut
        case .failure(let error):
            throw error
        }
    }

    /// 主动退出登录：返回最后的刷新令牌，用来通知服务器作废。
    @discardableResult
    public func end() -> String? {
        defer {
            tokens = nil
            refreshing?.task.cancel()
            refreshing = nil
        }
        return tokens?.refreshToken
    }
}
