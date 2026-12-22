import Foundation
import Testing
@testable import CoveKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 按顺序回放准备好的响应，并记下收到的请求。
actor Replay: HTTPTransport {
    private var replies: [HTTPReply]
    private(set) var requests: [URLRequest] = []
    init(_ bodies: String..., contentType: String = "application/json") {
        replies = bodies.map { HTTPReply(status: 200, contentType: contentType, body: Data($0.utf8)) }
    }
    func send(_ request: URLRequest) async throws -> HTTPReply {
        requests.append(request)
        guard !replies.isEmpty else { throw CloudreveError.unreachable }
        return replies.removeFirst()
    }
}

// 以下响应取自本机 4.6.0 测试实例。
private let listing = """
{"code":0,"data":{"files":[{"type":1,"id":"BotJ","name":"照片","created_at":"2026-12-22T08:14:43.119555757Z","updated_at":"2026-12-22T08:14:43.119555957Z","size":0,"metadata":null,"path":"cloudreve://my/%E7%85%A7%E7%89%87","capability":"w8edAQ==","owned":true,"primary_entity":"6DTP"}],"parent":{"type":1,"id":"VwhJ","name":"","created_at":"2026-12-22T08:14:43.112611272Z","updated_at":"2026-12-22T08:14:43Z","size":0,"metadata":null,"path":"cloudreve://my/","capability":"w8edAQ==","owned":true},"pagination":{"page":0,"page_size":50,"is_cursor":true,"next_token":"abc"},"props":{"capability":"w8edAQ==","max_page_size":2000,"order_by_options":["name"],"order_direction_options":["asc"]},"context_hint":"3e5acf36","mixed_type":false,"storage_policy":{"id":"r0h5","name":"Default storage policy","type":"local","max_size":0}},"msg":""}
"""
private let trash = """
{"code":0,"data":{"files":[],"parent":{"type":0,"id":"","name":"","created_at":"0001-01-01T00:00:00Z","updated_at":"0001-01-01T00:00:00Z","size":0,"metadata":null},"pagination":{"page":0,"page_size":100,"is_cursor":true}},"msg":""}
"""
private func pair(_ name: String, expiresIn seconds: TimeInterval = 3600) -> TokenPair {
    TokenPair(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", accessExpires: .now + seconds, refreshExpires: .now + 1_209_600)
}
private func server() throws -> ServerAddress { try ServerAddress("https://cloud.example.com") }

@Suite struct ClientTests {
    @Test func decodesListing() async throws {
        let transport = Replay(listing)
        let result = try await CloudreveClient(server: try server(), transport: transport)
            .list(.my.appending("C++"), order: FileOrder(key: .updatedAt, ascending: false))
        let folder = try #require(result.files.first)
        #expect(folder.isFolder && folder.uri.path == ["照片"])
        #expect(folder.can(.uploadFile) && folder.can(.enterFolder) && !folder.can(.restore))
        #expect(result.pagination.next == .token("abc"))
        #expect(result.storagePolicy?.uploadConcurrency == 1)
        let query = await transport.requests.first?.url?.query(percentEncoded: true)
        #expect(query == "uri=cloudreve%3A%2F%2Fmy%2FC%252B%252B&page_size=100&order_by=updated_at&order_direction=desc")
    }

    @Test func trashHasNoParent() async throws {
        let result = try await CloudreveClient(server: try server(), transport: Replay(trash)).list(.trash)
        #expect(result.parent == nil && result.pagination.next == nil)
    }

    @Test func offsetPagination() throws {
        func next(_ json: String) throws -> PageCursor? {
            try JSONDecoder().decode(FileListing.Pagination.self, from: Data(json.utf8)).next
        }
        #expect(try next(#"{"page":0,"page_size":50,"total_items":51}"#) == .page(1))
        #expect(try next(#"{"page":1,"page_size":50,"total_items":100}"#) == nil)
    }

    @Test func streamedSearch() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(listing.utf8)) as? [String: Any])
        let data = try #require(object["data"] as? [String: Any])
        let files = String(decoding: try JSONSerialization.data(withJSONObject: try #require(data["files"])), as: UTF8.self)
        let list = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        let result = try CloudreveClient.listing(fromEvents: "event:file\ndata:\(files)\n\nevent:list\ndata:\(list)\n\n")
        #expect(result.files.count == 1)
        #expect(throws: CloudreveError.self) { try CloudreveClient.listing(fromEvents: "event:file\ndata:\(files)\n\n") }
    }

    @Test func signInOutcomes() async throws {
        let transport = Replay(
            #"{"code":203,"data":"0fc03709-f15e","msg":""}"#,
            #"{"code":40080,"msg":"Incorrect password or email address"}"#,
            #"<html>502</html>"#
        )
        let client = CloudreveClient(server: try server(), transport: transport)
        guard case .needsOneTimeCode("0fc03709-f15e") = try await client.signIn(email: "a@b.c", password: "x") else {
            Issue.record("应该要两步验证"); return
        }
        await #expect(throws: CloudreveError.server(code: 40080, message: "Incorrect password or email address")) {
            _ = try await client.signIn(email: "a@b.c", password: "x")
        }
        await #expect(throws: CloudreveError.invalidResponse(status: 200)) {
            _ = try await client.signIn(email: "a@b.c", password: "x")
        }
    }

    @Test func retriesOnceWithFreshToken() async throws {
        let transport = Replay(#"{"code":401,"msg":"Login required"}"#, #"{"code":0,"data":{"total":10,"used":3},"msg":""}"#)
        let session = TokenSession(pair("old"), refresh: { _ in pair("new") }, changed: { _ in })
        let client = CloudreveClient(server: try server(), transport: transport, session: session)
        #expect(try await client.capacity() == Capacity(total: 10, used: 3))
        let sent = await transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(sent == ["Bearer access-old", "Bearer access-new"])
    }

    @Test func batchFailuresKeepWhichOnesFailed() throws {
        let json = #"{"code":40081,"msg":"x","aggregated_error":{"cloudreve://my/a":{"code":40016,"msg":"Path not exist"}}}"#
        let head = try JSONDecoder().decode(EnvelopeHead.self, from: Data(json.utf8))
        #expect(head.error == .server(code: 40081, message: "x", failures: ["cloudreve://my/a": 40016]))
    }

    @Test(arguments: ["2025-04-26T16:19:38.833494+08:00", "2025-04-26T08:19:38.833494000Z"])
    func dates(text: String) throws {
        #expect(abs(try #require(CloudreveJSON.date(from: text)).timeIntervalSince1970 - 1_745_655_578.833494) < 0.001)
    }
}

@Suite struct UploadRuleTests {
    @Test(arguments: [
        (#"{"id":"a","type":"local","max_size":0,"chunk_concurrency":4}"#, 1),
        (#"{"id":"a","type":"remote","max_size":0,"chunk_concurrency":4}"#, 1),
        (#"{"id":"a","type":"s3","max_size":0,"relay":true,"chunk_concurrency":4}"#, 1),
        (#"{"id":"a","type":"s3","max_size":0,"chunk_concurrency":4}"#, 4),
        (#"{"id":"a","type":"s3","max_size":0}"#, 1),
    ])
    func concurrency(json: String, expected: Int) throws {
        #expect(try JSONDecoder().decode(StoragePolicy.self, from: Data(json.utf8)).uploadConcurrency == expected)
    }
}

@Suite struct TokenSessionTests {
    actor Log {
        var refreshes = 0
        var changes: [TokenPair?] = []
        func refreshed() { refreshes += 1 }
        func changed(_ pair: TokenPair?) { changes.append(pair) }
    }

    @Test func refreshesOnceForEveryone() async throws {
        let log = Log()
        let session = TokenSession(pair("old", expiresIn: 5), refresh: { _ in
            await log.refreshed()
            try await Task.sleep(for: .milliseconds(50))
            return pair("new")
        }, changed: { await log.changed($0) })
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try await session.accessToken() } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(tokens == ["access-new"])
        #expect(await log.refreshes == 1)
        #expect(await log.changes.count == 1)
    }

    @Test func offlineKeepsSignedIn() async throws {
        let log = Log()
        let session = TokenSession(pair("old", expiresIn: 5), refresh: { _ in throw CloudreveError.unreachable }, changed: { await log.changed($0) })
        await #expect(throws: CloudreveError.unreachable) { try await session.accessToken() }
        #expect(await log.changes.isEmpty)
        #expect(await session.end() == "refresh-old")
    }

    @Test func rejectedRefreshSignsOut() async throws {
        let log = Log()
        let session = TokenSession(pair("old", expiresIn: 5), refresh: { _ in
            throw CloudreveError.server(code: 40020, message: "")
        }, changed: { await log.changed($0) })
        await #expect(throws: CloudreveError.signedOut) { try await session.accessToken() }
        #expect(await log.changes == [nil])
    }

    @Test func lateRefreshCannotUndoSignOut() async throws {
        let log = Log()
        let session = TokenSession(pair("old", expiresIn: 5), refresh: { _ in
            await log.refreshed()
            try? await Task.sleep(for: .milliseconds(80))
            return pair("new")
        }, changed: { await log.changed($0) })
        let waiting = Task { try await session.accessToken() }
        while await log.refreshes == 0 { await Task.yield() }
        await session.end()
        await #expect(throws: CloudreveError.signedOut) { try await waiting.value }
        #expect(await log.changes.isEmpty)
    }
}
