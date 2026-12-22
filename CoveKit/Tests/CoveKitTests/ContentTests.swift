import Foundation
import Testing
@testable import CoveKit

private func file(_ name: String, size: Int = 1651, metadata: String = "{}") throws -> RemoteFile {
    let json = #"{"type":0,"id":"Q8FE","name":"\#(name)","created_at":"2026-12-22T08:59:28Z","updated_at":"2026-12-22T08:59:28Z","size":\#(size),"metadata":\#(metadata),"path":"cloudreve://my/a","primary_entity":"nJt7"}"#
    return try CloudreveJSON.decoder().decode(RemoteFile.self, from: Data(json.utf8))
}

@Suite struct ContentTests {
    @Test func asksForThisVersion() async throws {
        // 取自本机 4.6.0 测试实例。
        let transport = Replay(#"{"code":0,"data":{"urls":[{"url":"http://127.0.0.1:15212/api/v4/file/content/nJt7/0/%E5%9B%BE%201.png?sign=zqnY%3D%3A1797934590"}],"expires":"2026-12-22T10:16:30.113131273Z"},"msg":""}"#)
        let client = CloudreveClient(server: try ServerAddress("https://cloud.example.com"), transport: transport)
        let signed = try await client.contentURL(of: try file("图 1.png"))
        #expect(signed.url.path(percentEncoded: false).hasSuffix("图 1.png") && signed.expires != nil)
        let body = String(decoding: try #require(await transport.requests.last?.httpBody), as: UTF8.self)
        #expect(body.contains(#""entity":"nJt7""#))
    }

    @Test func errorPageIsNotTheFile() throws {
        let file = try file("a.bin")
        try CloudreveClient.check(status: 200, received: 1651, head: Data("%PDF".utf8), for: file)
        let expired = Data(#"{"code":40005,"msg":"sign expired"}"#.utf8)
        #expect(throws: CloudreveError.server(code: 40005, message: "sign expired")) {
            try CloudreveClient.check(status: 200, received: Int64(expired.count), head: expired, for: file)
        }
        #expect(throws: CloudreveError.incompleteDownload) {
            try CloudreveClient.check(status: 200, received: 1000, head: Data("%PDF".utf8), for: file)
        }
        #expect(throws: CloudreveError.incompleteDownload) {
            try CloudreveClient.check(status: 403, received: 1651, head: Data("<Error/>".utf8), for: file)
        }
    }

    @Test func kinds() throws {
        #expect(FileKind(name: "IMG.HEIC") == .image && FileKind(name: "a.tar.gz") == .archive)
        #expect(FileKind(name: ".png") == .other && FileKind(name: "png") == .other)
        #expect(FileKind.isPlayable(name: "a.MP4") && !FileKind.isPlayable(name: "a.mkv"))
        #expect(try file("a.png").mayHaveThumbnail)
        #expect(try !file("a.png", metadata: #"{"thumb:disabled":""}"#).mayHaveThumbnail)
        #expect(try !file("a.txt").mayHaveThumbnail)
    }
}
