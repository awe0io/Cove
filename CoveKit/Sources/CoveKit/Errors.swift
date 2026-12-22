import Foundation

public enum CloudreveError: Error, Equatable, Sendable {
    /// 服务器明确拒绝。`failures` 是批量操作里没成的那几个（地址 → 错误码），其余的已经生效。
    case server(code: Int, message: String, failures: [String: Int] = [:])
    /// 令牌失效，要重新登录。
    case signedOut
    /// 连不上：断网、超时、证书不对。登录状态保持不变。
    case unreachable
    /// 回来的不是 Cloudreve 的格式（比如被反向代理换成了网页）。
    case invalidResponse(status: Int)

    public var code: Int? {
        if case .server(let code, _, _) = self { code } else { nil }
    }

    public var userMessage: String {
        switch self {
        case .signedOut: "登录已失效，请重新登录"
        case .unreachable: "连不上服务器"
        case .invalidResponse: "服务器返回的内容看不懂，请检查地址"
        case .server(let code, let message, _):
            switch code {
            case 403, 40007: "没有权限这样做"
            case 404, 40016, 40044: "文件或文件夹已经不在了"
            case 40004: "这里已经有同名的文件"
            case 40017: "这个账号被停用了"
            case 40018: "账号还没激活，请先查收激活邮件"
            case 40020, 40069, 40080: "邮箱或密码不对"
            case 40022: "验证码不对，请重新输入"
            case 40023: "登录等待太久，请重新输入密码"
            case 40026, 40027: "图片验证码不对，请重新输入"
            case 40052: "这个名字不能用，换一个试试"
            case 40051: "网盘空间不够了"
            case 40073: "文件正在被别处使用，请稍后再试"
            case 40081: "有几项没有成功"
            default: message.isEmpty ? "服务器出错了（\(code)）" : "服务器出错了：\(message)（\(code)）"
            }
        }
    }
}
