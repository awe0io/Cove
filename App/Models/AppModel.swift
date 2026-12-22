import CoveKit
import Foundation
import Observation

/// 登录着的账号和它的接口。换账号就换一个新的。
@MainActor final class ActiveAccount: Identifiable {
    let id: UUID
    let server: ServerAddress
    let user: User
    let client: CloudreveClient
    let actions: FileActions
    let files: FileCache
    let uploads: UploadCenter
    let shares: ShareCenter
    fileprivate let session: TokenSession

    fileprivate init(_ account: StoredAccount, changed: @escaping @MainActor @Sendable (UUID, TokenPair?) -> Void) {
        server = account.server
        user = account.user
        let accountID = UUID()
        id = accountID
        let anonymous = CloudreveClient(server: account.server)
        session = TokenSession(
            account.tokens,
            refresh: { try await anonymous.refresh($0) },
            changed: { await changed(accountID, $0) }
        )
        client = anonymous.authenticated(by: session)
        actions = FileActions(client: client)
        shares = ShareCenter(client: client, actions: actions)
        // 同一台服务器的同一个人，重新登录后还是这份缓存和上传队列。
        let key = "\(server.url.host() ?? "")-\(server.url.port ?? 0)-\(user.id)"
        files = FileCache(client: client, storageKey: key)
        uploads = UploadCenter(client: client, actions: actions, storageKey: key)
    }
}

@MainActor @Observable final class AppModel {
    private(set) var account: ActiveAccount?
    /// 登录页顶上要说的话（比如登录已失效）。
    private(set) var signInNotice: String?

    @ObservationIgnored private let store = AccountStore()

    init() {
        // 有存着的令牌就先进主界面，令牌行不行等第一次请求时服务器说了算。
        if let stored = try? store.load() { activate(stored) }
    }

    func signIn(_ server: ServerAddress, _ result: SignedInAccount) {
        let stored = StoredAccount(server: server, user: result.user, tokens: result.token)
        // 钥匙串写不进去也先让人用着，下次打开要重新登录。
        try? store.save(stored)
        signInNotice = nil
        activate(stored)
    }

    func signOut() {
        guard let account else { return }
        self.account = nil
        store.clear()
        account.files.close()
        let cancelUploads = account.uploads.close()
        Task {
            // 还在等撤销的删除先发出去，令牌作废后就没机会了。
            await account.actions.settle()
            await cancelUploads()
            // 通知服务器作废；连不上也不拦着退出。
            guard let token = await account.session.end() else { return }
            try? await CloudreveClient(server: account.server).signOut(refreshToken: token)
        }
    }

    private func activate(_ stored: StoredAccount) {
        account = ActiveAccount(stored) { [weak self] id, tokens in self?.tokensChanged(id, tokens) }
    }

    private func tokensChanged(_ id: UUID, _ tokens: TokenPair?) {
        // 已经退出或换了账号，迟到的结果不管。
        guard let account, account.id == id else { return }
        if let tokens {
            try? store.save(StoredAccount(server: account.server, user: account.user, tokens: tokens))
        } else {
            self.account = nil
            store.clear()
            account.files.close()
            account.uploads.suspend()
            signInNotice = CloudreveError.signedOut.userMessage
        }
    }
}
