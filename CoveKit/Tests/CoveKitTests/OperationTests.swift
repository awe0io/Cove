import Foundation
import Testing
@testable import CoveKit

// 响应取自本机 4.6.0 和 4.20.0 测试实例。
private let ok = #"{"code":0,"msg":""}"#
private func client(_ transport: Replay) throws -> CloudreveClient {
    CloudreveClient(server: try ServerAddress("https://cloud.example.com"), transport: transport)
}
/// 最后一次请求的内容，键按字母排好，方便比较。
private func body(_ transport: Replay) async throws -> String {
    let data = try #require(await transport.requests.last?.httpBody)
    let object = try JSONSerialization.jsonObject(with: data)
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

@Suite struct OperationTests {
    @Test func createsFolder() async throws {
        let transport = Replay(#"{"code":0,"data":{"type":1,"id":"pet6","name":"A B","created_at":"2026-12-22T08:58:18.488246452Z","updated_at":"2026-12-22T08:58:18.488246652Z","size":0,"metadata":null,"path":"cloudreve://my/A%20B"},"msg":""}"#)
        let folder = try await client(transport).createFolder(.my.appending("A B"))
        #expect(folder.id == "pet6" && folder.uri == .my.appending("A B"))
        #expect(try await body(transport) == #"{"err_on_conflict":true,"type":"folder","uri":"cloudreve://my/A%20B"}"#)
    }

    @Test func conflictThrows() async throws {
        let transport = Replay(#"{"code":40004,"msg":"Object existed"}"#)
        await #expect(throws: CloudreveError.server(code: 40004, message: "Object existed")) {
            _ = try await client(transport).move([.my.appending("a")], to: .my.appending("b"))
        }
        #expect(try await body(transport) == #"{"copy":false,"dst":"cloudreve://my/b","uris":["cloudreve://my/a"]}"#)
    }

    @Test func partialFailureNamesTheOnesThatFailed() async throws {
        // 服务器的转义写法和我们的不一定一样，要按解码后的路径对上。
        let transport = Replay(#"{"code":40081,"msg":"x","aggregated_error":{"cloudreve://my/a+b%20(1)":{"code":40016,"msg":"Path not exist"}}}"#)
        let failures = try await client(transport).delete([.my.appending("a+b (1)"), .my.appending("ok")])
        #expect(failures == [.my.appending("a+b (1)"): 40016])
        #expect(await transport.requests.last?.httpMethod == "DELETE")
    }

    @Test func purgeOnlyTakesTrash() async throws {
        let transport = Replay(ok)
        await #expect(throws: CloudreveError.self) { _ = try await client(transport).purge([.my.appending("a")]) }
        #expect(await transport.requests.isEmpty)
        #expect(try await client(transport).purge([.trash.appending("8af4")]).isEmpty)
        #expect(try await body(transport) == #"{"skip_soft_delete":true,"uris":["cloudreve://trash/8af4"]}"#)
    }

    @Test func trashedFileRemembersItsPlace() throws {
        let json = #"{"type":0,"id":"Q8FE","name":"x","created_at":"2026-12-22T08:59:28Z","updated_at":"2026-12-22T08:59:28Z","size":0,"metadata":{"sys:expected_collect_time":"1798534768","sys:restore_uri":"cloudreve://my/t/x"},"path":"cloudreve://trash/8af4","capability":"AMIK"}"#
        let file = try CloudreveJSON.decoder().decode(RemoteFile.self, from: Data(json.utf8))
        #expect(file.originalURI?.path == ["t", "x"] && file.expiresAt == Date(timeIntervalSince1970: 1_798_534_768))
        #expect(file.can(.restore) && file.can(.deleteFile) && !file.can(.softDelete))
    }

    @Test func fileNames() {
        #expect(FileName.problem(in: "报告 (1).pdf") == nil && FileName.problem(in: "...") == nil)
        #expect(FileName.problem(in: "") == .empty && FileName.problem(in: "..") == .reserved)
        #expect(FileName.problem(in: "a:b") == .illegalCharacter(":"))
        #expect(FileName.problem(in: String(repeating: "中", count: 85)) == nil)
        #expect(FileName.problem(in: String(repeating: "中", count: 86)) == .tooLong)
    }
}
