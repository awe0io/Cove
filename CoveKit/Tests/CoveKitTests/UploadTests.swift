import Foundation
import Testing
@testable import CoveKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private func session(_ type: String, chunk: Int64 = 10, relay: Bool = false, urls: [String] = []) throws -> UploadSession {
    let list = String(decoding: try JSONEncoder().encode(urls), as: UTF8.self)
    return try JSONDecoder().decode(UploadSession.self, from: Data("""
    {"session_id":"5adf0755","upload_id":"","chunk_size":\(chunk),"expires":1798018726,"upload_urls":\(list),"credential":"slave-sign",\
    "completeURL":"https://s3.example.com/a?uploadId=1","callback_secret":"MTyY",\
    "storage_policy":{"id":"5ZCd","name":"p","type":"\(type)","max_size":0,"relay":\(relay)},"uri":"cloudreve://my/a.txt"}
    """.utf8))
}
private func client(_ transport: Replay = Replay()) throws -> CloudreveClient {
    CloudreveClient(server: try ServerAddress("https://cloud.example.com"), transport: transport)
}

@Suite struct UploadTests {
    @Test func chunksCoverTheFile() throws {
        #expect(try session("local").chunks(of: 25) == [0..<10, 10..<20, 20..<25])
        #expect(try session("local").chunks(of: 20) == [0..<10, 10..<20])
        #expect(try session("local").chunks(of: 0) == [0..<0])
        #expect(try session("s3", chunk: 0).chunks(of: 25) == [0..<25])
    }

    @Test func tokenOnlyGoesToTheServer() throws {
        let urls = ["https://s3.example.com/a?partNumber=1&sig=x%2By", "https://s3.example.com/a?partNumber=2"]
        let local = try client().chunkRequest(try session("local"), index: 1, accessToken: "T")
        #expect(local.url?.absoluteString == "https://cloud.example.com/api/v4/file/upload/5adf0755/1")
        #expect(local.value(forHTTPHeaderField: "Authorization") == "Bearer T" && local.httpMethod == "POST")
        let relayed = try client().chunkRequest(try session("s3", relay: true, urls: urls), index: 0, accessToken: "T")
        #expect(relayed.url?.host() == "cloud.example.com")
        let remote = try client().chunkRequest(try session("remote", urls: ["https://node.example.com/up"]), index: 2, accessToken: "T")
        #expect(remote.url?.absoluteString == "https://node.example.com/up?chunk=2")
        #expect(remote.value(forHTTPHeaderField: "Authorization") == "slave-sign")
        let s3 = try client().chunkRequest(try session("s3", urls: urls), index: 0, accessToken: "T")
        #expect(s3.url?.absoluteString == urls[0] && s3.httpMethod == "PUT")
        #expect(s3.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(throws: CloudreveError.unsupportedStorage("qiniu")) {
            _ = try client().chunkRequest(try session("qiniu"), index: 0, accessToken: "T")
        }
    }

    @Test func outcomes() {
        func local(_ body: String, _ status: Int = 200) -> ChunkOutcome { .of(.local, status: status, etag: nil, body: Data(body.utf8)) }
        #expect(local(#"{"code":0,"msg":""}"#) == .done(etag: nil))
        #expect(local(#"{"code":40011,"msg":""}"#) == .needsCheck && local(#"{"code":401,"msg":""}"#) == .needsCheck)
        #expect(local(#"{"code":40051,"msg":"x"}"#) == .rejected(.server(code: 40051, message: "x")))
        #expect(local("<html>", 502) == .retry && local("<html>", 413) == .rejected(.server(code: 413, message: "")))
        #expect(ChunkOutcome.of(.s3, status: 200, etag: "\"a\"", body: Data()) == .done(etag: "\"a\""))
        #expect(ChunkOutcome.of(.s3, status: 200, etag: nil, body: Data()) == .rejected(.storage(code: "NoETag")))
        #expect(ChunkOutcome.of(.oss, status: 503, etag: nil, body: Data()) == .retry)
        #expect(ChunkOutcome.of(.cos, status: 403, etag: nil, body: Data()) == .needsCheck)
    }

    @Test func finishesS3() async throws {
        let transport = Replay("<CompleteMultipartUploadResult/>", #"{"code":0,"msg":""}"#)
        try await client(transport).finishUpload(try session("s3"), etags: [1: "\"b\"", 0: "\"a\""])
        let sent = await transport.requests
        #expect(sent.map { $0.httpMethod } == ["POST", "GET"])
        #expect(String(decoding: sent[0].httpBody ?? Data(), as: UTF8.self) == "<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>\"a\"</ETag></Part><Part><PartNumber>2</PartNumber><ETag>\"b\"</ETag></Part></CompleteMultipartUpload>")
        #expect(sent[1].url?.path() == "/api/v4/callback/s3/5adf0755/MTyY")
    }

    @Test func errorInsideOKIsAnError() async throws {
        let transport = Replay("<?xml version=\"1.0\"?><Error><Code>InvalidPart</Code></Error>")
        await #expect(throws: CloudreveError.storage(code: "InvalidPart")) {
            try await client(transport).finishUpload(try session("s3"), etags: [0: "a"])
        }
    }

    @Test func repeatedMergeStillCallsBack() async throws {
        let transport = Replay("<Error><Code>NoSuchUpload</Code></Error>", #"{"code":0,"msg":""}"#)
        try await client(transport).finishUpload(try session("cos"), etags: [0: "a"])
        #expect(await transport.requests.count == 2)
        #expect(await transport.requests[0].value(forHTTPHeaderField: "x-cos-forbid-overwrite") == "true")
    }

    @Test func sameSizeOverwriteIsNotMistakenForDone() async throws {
        let old = #"{"code":0,"data":{"type":0,"id":"Q8FE","name":"a.txt","created_at":"2026-12-22T08:59:28Z","updated_at":"2026-12-22T08:59:28Z","size":3,"metadata":{},"path":"cloudreve://my/a.txt","primary_entity":"V1UQ"},"msg":""}"#
        let transport = Replay(old, old, #"{"code":40016,"msg":"Path not exist"}"#)
        let client = try client(transport)
        #expect(try await client.uploadedFile(.my.appending("a.txt"), size: 3, replacing: "V1UQ") == nil)
        #expect(try await client.uploadedFile(.my.appending("a.txt"), size: 3, replacing: nil)?.id == "Q8FE")
        #expect(try await client.uploadedFile(.my.appending("a.txt"), size: 3, replacing: nil) == nil)
    }

    @Test func survivesSaving() throws {
        let original = try session("s3", urls: ["https://s3.example.com/a"])
        #expect(try JSONDecoder().decode(UploadSession.self, from: JSONEncoder().encode(original)) == original)
        #expect(original.isExpired(now: Date(timeIntervalSince1970: 1_798_018_500)))
        #expect(!original.isExpired(now: Date(timeIntervalSince1970: 1_798_010_000)))
    }

    @Test func numberedNames() {
        #expect(FileName.numbered("报告.pdf", 1) == "报告 (1).pdf" && FileName.numbered(".env", 2) == ".env (2)")
        let long = FileName.numbered(String(repeating: "中", count: 84) + ".txt", 1)
        #expect(long.utf8.count <= 255 && long.hasSuffix("中 (1).txt"))
    }
}
