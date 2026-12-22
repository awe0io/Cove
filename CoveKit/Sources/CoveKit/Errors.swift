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
    /// 下载回来的大小对不上，不完整。
    case incompleteDownload
    /// 接口通，但放文件的那个地址连不上：多半是服务器的“站点地址”或对象存储没设对。
    case contentUnreachable(host: String)
    /// 对象存储拒绝，`code` 是它给的错误名或状态码。
    case storage(code: String)
    /// 这种存储还传不了。
    case unsupportedStorage(String)
    /// 传完了，但服务器上看不到这个文件。
    case uploadNotConfirmed
    /// 手机空间不够，还差这么多字节。
    case notEnoughSpace(missing: Int64)

    public var code: Int? {
        if case .server(let code, _, _) = self { code } else { nil }
    }

    public var userMessage: String {
        switch self {
        case .signedOut: "登录已失效，请重新登录"
        case .unreachable: "连不上服务器"
        case .invalidResponse: "服务器返回的内容看不懂，请检查地址"
        case .incompleteDownload: "文件没有下载完整，请重试"
        case .contentUnreachable(let host): "连不上存放文件的地址（\(host)），请检查网络或服务器的站点地址"
        case .notEnoughSpace(let missing): "手机空间不够，还差 \(ByteCountFormatter.string(fromByteCount: missing, countStyle: .file))"
        case .uploadNotConfirmed: "服务器没有确认收到，请重试"
        case .storage(let code): "存储空间那边出错了（\(code)）"
        case .unsupportedStorage(let type): "还不支持往这种存储上传（\(type)）"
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
            case 413: "服务器限制了单次上传的大小，请调大反向代理的限制"
            case 40011: "上传已过期，请重试"
            case 40049: "文件太大，超过了服务器的限制"
            case 40050: "服务器不允许这种类型的文件"
            case 40077: "文件内容已经不在了"
            case 40073: "文件正在被别处使用，请稍后再试"
            case 40081: "有几项没有成功"
            default: message.isEmpty ? "服务器出错了（\(code)）" : "服务器出错了：\(message)（\(code)）"
            }
        }
    }
}
