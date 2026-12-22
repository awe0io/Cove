import Foundation

/// 带签名的临时地址，不需要也不能带账号令牌。域名来自服务器的“站点地址”或对象存储，不一定是用户填的那个。
public struct SignedURL: Decodable, Hashable, Sendable {
    public let url: URL
    public let expires: Date?
}

extension CloudreveClient {
    /// 文件内容的地址，支持 Range。带上版本编号，中途被别处改了也不会前后接成两个版本。
    public func contentURL(of file: RemoteFile) async throws -> SignedURL {
        struct Body: Encodable { let uris: [CloudreveURI]; let entity: String? }
        struct Response: Decodable { let urls: [Item]; let expires: Date? }
        struct Item: Decodable { let url: URL }
        let response: Response = try await value("POST", "/file/url", body: Body(uris: [file.uri], entity: file.primaryEntity))
        guard let first = response.urls.first else { throw CloudreveError.invalidResponse(status: 200) }
        return SignedURL(url: first.url, expires: response.expires)
    }

    /// 服务器现做缩略图，第一次可能要等几秒；做不出来会抛错，并在文件上记下 `thumb:disabled`。
    public func thumbnailURL(of file: RemoteFile) async throws -> SignedURL {
        try await value("GET", "/file/thumb", query: [("uri", file.uri.string)])
    }

    /// 下完核对一遍：地址失效时服务器回的是 HTTP 200 加一段错误 JSON，不能当成文件存下来。
    /// `head` 是开头的一段内容。
    public static func check(status: Int, received: Int64, head: Data, for file: RemoteFile) throws {
        if (200..<300).contains(status), received == file.size { return }
        if let envelope = try? JSONDecoder().decode(EnvelopeHead.self, from: head), envelope.code != 0 { throw envelope.error }
        throw CloudreveError.incompleteDownload
    }
}

extension RemoteFile {
    public var fileKind: FileKind { FileKind(name: name) }

    /// 值不值得去要缩略图：图片和视频才有，服务器试过做不出来的不再要。
    public var mayHaveThumbnail: Bool {
        !isFolder && !isUploading && size > 0 && metadata?["thumb:disabled"] == nil
            && (fileKind == .image || fileKind == .video)
    }
}

/// 按后缀分的类型，决定图标和用什么打开。
public enum FileKind: Sendable {
    case image, video, audio, document, spreadsheet, presentation, archive, other

    public init(name: String) {
        self = switch Self.fileExtension(name) {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "avif", "bmp", "tif", "tiff", "svg", "raw", "dng", "cr2", "nef", "arw": .image
        case "mp4", "mov", "m4v", "mkv", "avi", "webm", "ts", "flv", "wmv", "mpg", "mpeg", "3gp", "rmvb": .video
        case "mp3", "m4a", "aac", "wav", "flac", "aiff", "caf", "ogg", "opus", "ape", "wma": .audio
        case "pdf", "doc", "docx", "txt", "md", "pages", "rtf": .document
        case "xls", "xlsx", "csv", "numbers": .spreadsheet
        case "ppt", "pptx", "key": .presentation
        case "zip", "rar", "7z", "tar", "gz", "xz", "bz2", "zst": .archive
        default: .other
        }
    }

    /// 系统播放器放得了的格式；其余的（MKV、AVI、OGG 等）要交给别的 App。
    public static func isPlayable(name: String) -> Bool {
        ["mp4", "mov", "m4v", "3gp", "mp3", "m4a", "aac", "wav", "flac", "aiff", "caf"].contains(fileExtension(name))
    }

    private static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }
}
