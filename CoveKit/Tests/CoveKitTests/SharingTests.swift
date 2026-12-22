import Foundation
import Testing
@testable import CoveKit

// 响应取自本机 4.6.0 和 4.20.0 测试实例，去掉了账号信息。
private let link = #"{"id":"GEH3","name":"Report A.txt","remain_downloads":3,"visited":2,"expires":"2026-12-22T11:16:35.355671292Z","unlocked":true,"password_protected":true,"source_type":0,"created_at":"2026-12-22T10:16:35.356255292Z","expired":false,"url":"https://cloud.example.com/s/GEH3/abc123","show_readme":true,"size":2,"is_private":true,"password":"abc123","share_view":true,"note":"n"}"#
private let folder = #"{"id":"bPCb","name":"夹 1","visited":0,"unlocked":true,"source_type":1,"created_at":"2026-12-22T10:16:34.998646665Z","expired":true,"url":"https://cloud.example.com/s/bPCb"}"#

private func client(_ transport: Replay) throws -> CloudreveClient {
    CloudreveClient(server: try ServerAddress("https://cloud.example.com"), transport: transport)
}
private func decode(_ json: String) throws -> SharedLink {
    try CloudreveJSON.decoder().decode(SharedLink.self, from: Data(json.utf8))
}
private func body(_ transport: Replay) async throws -> [String: String] {
    let data = try #require(await transport.requests.last?.httpBody)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return object.mapValues { "\($0)" }
}

@Suite struct SharingTests {
    @Test func decodesList() async throws {
        let transport = Replay(
            #"{"code":0,"data":{"shares":[\#(link),\#(folder)],"pagination":{"page":0,"page_size":50,"is_cursor":true,"next_token":"t"}},"msg":""}"#,
            #"{"code":0,"data":{"shares":null,"pagination":{"page":0,"page_size":50,"is_cursor":true}},"msg":""}"#
        )
        let client = try client(transport)
        let page = try await client.sharedLinks()
        #expect(page.links.map(\.id) == ["GEH3", "bPCb"] && page.next == .token("t"))
        #expect(page.links[0].terms.downloads == 3 && page.links[0].terms.expires != nil && !page.links[0].isFolder)
        #expect(page.links[1].isFolder && page.links[1].isExpired && page.links[1].password == nil && page.links[1].terms == ShareTerms())
        let last = try await client.sharedLinks(cursor: page.next)
        #expect(last.links.isEmpty && last.next == nil)
        #expect(await transport.requests.last?.url?.query()?.contains("next_page_token=t") == true)
    }

    @Test func passwordCanBeLeftOut() throws {
        #expect(try decode(link).urlWithoutPassword.absoluteString == "https://cloud.example.com/s/GEH3")
        #expect(try decode(folder).urlWithoutPassword.absoluteString == "https://cloud.example.com/s/bPCb")
    }

    @Test func createsLink() async throws {
        let transport = Replay(#"{"code":0,"data":"https://cloud.example.com/s/a/pw1","msg":""}"#)
        let now = Date(timeIntervalSince1970: 1000)
        let url = try await client(transport).share(
            .my.appending("a"), password: "pw1", terms: ShareTerms(expires: now + 3600, downloads: 5), now: now
        )
        #expect(url.absoluteString == "https://cloud.example.com/s/a/pw1")
        #expect(await transport.requests.last?.httpMethod == "PUT")
        let body = try await body(transport)
        #expect(body["password"] == "pw1" && body["expire"] == "3600" && body["downloads"] == "5" && body["uri"] == "cloudreve://my/a")
    }

    @Test func updateKeepsWhatTheWebSet() async throws {
        let transport = Replay(#"{"code":0,"data":"https://cloud.example.com/s/GEH3/abc123","msg":""}"#)
        try await client(transport).update(try decode(link), source: .my.appending("a"), terms: ShareTerms())
        #expect(await transport.requests.last?.url?.path() == "/api/v4/share/GEH3")
        let body = try await body(transport)
        #expect(body["note"] == "n" && body["password"] == "abc123" && body["expire"] == "0" && body["downloads"] == "0")
        let flags = try #require(await transport.requests.last?.httpBody.map { String(decoding: $0, as: UTF8.self) })
        #expect(flags.contains(#""share_view":true"#) && flags.contains(#""show_readme":true"#) && flags.contains(#""is_private":true"#))
    }

    @Test func usedUpNeverBecomesUnlimited() throws {
        #expect(ShareTerms(downloads: 0).limit == 1 && ShareTerms().limit == 0 && ShareTerms(downloads: 5).limit == 5)
        let usedUp = try decode(link).with(ShareTerms(downloads: 0))
        let renewed = try decode(folder).with(ShareTerms())
        #expect(usedUp.isExpired && !renewed.isExpired)
    }

    @Test func secondsNeverRoundDownToForever() {
        let now = Date(timeIntervalSince1970: 1000)
        #expect(ShareTerms(expires: now - 50).seconds(from: now) == 1 && ShareTerms(expires: now + 0.2).seconds(from: now) == 1)
        #expect(ShareTerms().seconds(from: now) == 0)
    }

    @Test func sourceOfSingleFileIsItsFolder() async throws {
        let reply = #"{"code":0,"data":{"name":"Report A.txt","source_uri":"cloudreve://Gvi9@my/%E5%A4%B9%201"},"msg":""}"#
        let transport = Replay(reply, reply)
        let client = try client(transport)
        #expect(try await client.source(of: try decode(link)).path == ["夹 1", "Report A.txt"])
        #expect(await transport.requests.last?.url?.query()?.contains("password=abc123") == true)
        #expect(try await client.source(of: try decode(folder)).path == ["夹 1"])
    }

    @Test func linksOfOneFile() async throws {
        let transport = Replay(
            #"{"code":0,"data":{"name":"a","extended_info":{"storage_used":2,"shares":[\#(link)]}},"msg":""}"#,
            #"{"code":0,"data":{"name":"a","extended_info":{"storage_used":2}},"msg":""}"#
        )
        let client = try client(transport)
        #expect(try await client.sharedLinks(of: .my.appending("a")).map(\.id) == ["GEH3"])
        #expect(try await client.sharedLinks(of: .my.appending("a")).isEmpty)
    }

    @Test func passwords() {
        #expect(SharePassword.isValid("abC123") && SharePassword.isValid(String(repeating: "a", count: 32)))
        #expect(!SharePassword.isValid("") && !SharePassword.isValid("a b") && !SharePassword.isValid("密码"))
        #expect(!SharePassword.isValid(String(repeating: "a", count: 33)))
        #expect((0..<50).allSatisfy { _ in SharePassword.isValid(SharePassword.random()) })
    }

    @Test func searchByCategory() throws {
        #expect(CloudreveURI.my.appending("a").searching(.image).string == "cloudreve://my/a?category=image")
        func file(_ name: String, type: Int = 0) throws -> RemoteFile {
            let json = #"{"type":\#(type),"id":"a","name":"\#(name)","created_at":"2026-12-22T08:59:28Z","updated_at":"2026-12-22T08:59:28Z","size":0,"path":"cloudreve://my/a"}"#
            return try CloudreveJSON.decoder().decode(RemoteFile.self, from: Data(json.utf8))
        }
        let (sheet, folder) = (try file("a.xlsx"), try file("a.jpg", type: 1))
        #expect(SearchCategory.document.matches(sheet) && !SearchCategory.image.matches(sheet))
        #expect(!SearchCategory.image.matches(folder))
    }

    @Test func searchWithoutPagination() throws {
        let listing = try CloudreveJSON.decoder().decode(FileListing.self, from: Data(#"{"files":[],"pagination":null}"#.utf8))
        #expect(listing.files.isEmpty && listing.pagination.next == nil)
    }
}
