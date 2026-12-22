import CoveKit
import Foundation
import Observation

/// 分步登录：服务器 → 邮箱 → 密码 →（站点要求时）图片验证码 →（开了才问）两步验证。
@MainActor @Observable final class SignInModel {
    enum Step: Int, Comparable {
        case server, email, password, captcha, oneTimeCode
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    private(set) var step = Step.server
    private(set) var isWorking = false
    private(set) var problem: String?
    /// 每次出错加一，界面靠它晃一下、震一下。
    private(set) var failures = 0
    private(set) var site: SiteInfo?
    private(set) var captcha: CaptchaImage?

    var serverText = ""
    var email = ""
    var password = ""
    var captchaText = ""
    var oneTimeCode = ""

    private(set) var server: ServerAddress?
    @ObservationIgnored private var client: CloudreveClient?
    @ObservationIgnored private var pendingSession: String?

    var canSubmit: Bool {
        guard !isWorking else { return false }
        return switch step {
        case .server: !serverText.trimmingCharacters(in: .whitespaces).isEmpty
        case .email: Self.looksLikeEmail(trimmedEmail)
        case .password: password.count >= 4
        case .captcha: captcha != nil && !captchaText.isEmpty
        case .oneTimeCode: oneTimeCode.count == 6
        }
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespaces) }

    /// 回到前面某一步去改，后面填过的作废。
    func edit(_ target: Step) {
        guard target < step, !isWorking else { return }
        step = target
        problem = nil
        password = ""
        resetChallenges()
    }

    /// 返回登录好的账号；还有下一步就返回 nil。
    func submit() async -> (ServerAddress, SignedInAccount)? {
        guard canSubmit else { return nil }
        isWorking = true
        problem = nil
        defer { isWorking = false }
        do {
            switch step {
            case .server: try await connect()
            case .email: step = .password
            case .password:
                if site?.captcha == .image {
                    step = .captcha
                    await reloadCaptcha()
                } else {
                    return try await signIn()
                }
            case .captcha: return try await signIn()
            case .oneTimeCode:
                guard let client, let server, let pendingSession else { return nil }
                let account = try await client.signIn(oneTimeCode: oneTimeCode, session: pendingSession)
                password = ""
                return (server, account)
            }
        } catch let error as CloudreveError {
            await recover(from: error)
        } catch let error as ServerAddress.Problem {
            switch error {
            case .empty, .malformed: fail("地址不对，应该像 cloud.example.com")
            case .insecureRemote: fail("这个地址没有加密，密码会被别人看到。请改用 https")
            }
        } catch {
            fail(CloudreveError.unreachable.userMessage)
        }
        return nil
    }

    func reloadCaptcha() async {
        captchaText = ""
        captcha = nil
        captcha = try? await client?.captcha()
        if captcha == nil { fail("验证码没加载出来，点图片重试") }
    }

    private func connect() async throws {
        let server = try ServerAddress(serverText)
        let client = CloudreveClient(server: server)
        let site: SiteInfo
        do { site = try await client.site() } catch CloudreveError.invalidResponse, CloudreveError.server {
            return fail("这个地址上没找到 Cloudreve")
        }
        guard site.version.isSupported else {
            return fail("服务器版本是 \(site.version)，需要 \(ServerVersion.minimum) 或更高")
        }
        if case .unsupported = site.captcha {
            return fail("这个站点用的验证码 Cove 还不支持")
        }
        self.server = server
        self.client = client
        self.site = site
        serverText = server.display
        step = .email
    }

    private func signIn() async throws -> (ServerAddress, SignedInAccount)? {
        guard let client, let server else { return nil }
        let answer = captcha.map { CaptchaAnswer(ticket: $0.ticket, text: captchaText) }
        switch try await client.signIn(email: trimmedEmail, password: password, captcha: answer) {
        case .signedIn(let account):
            password = ""
            return (server, account)
        case .needsOneTimeCode(let session):
            pendingSession = session
            step = .oneTimeCode
            return nil
        }
    }

    private func recover(from error: CloudreveError) async {
        switch (step, error.code) {
        case (.captcha, 40026), (.captcha, 40027):
            await reloadCaptcha()
        case (.captcha, _) where error != .unreachable:
            // 密码不对：验证码是一次性的，回密码那步重来。
            step = .password
            resetChallenges()
        case (.oneTimeCode, 40022):
            oneTimeCode = ""
        case (.oneTimeCode, _) where error != .unreachable:
            step = .password
            resetChallenges()
        default: break
        }
        fail(error.userMessage)
    }

    private func resetChallenges() {
        captcha = nil
        captchaText = ""
        oneTimeCode = ""
        pendingSession = nil
    }

    private func fail(_ message: String) {
        problem = message
        failures += 1
    }

    private static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasSuffix(".")
    }
}
