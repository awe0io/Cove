import Foundation
import Testing
@testable import CoveKit

@Suite struct AddressTests {
    @Test(arguments: [
        ("cloud.example.com", "https://cloud.example.com"),
        ("  https://Cloud.Example.com/home?path=1 ", "https://cloud.example.com"),
        ("https://cloud.example.com:443/", "https://cloud.example.com"),
        ("https://cloud.example.com:8443", "https://cloud.example.com:8443"),
        ("http://192.168.1.10:5212/session/signin", "http://192.168.1.10:5212"),
        ("http://nas.local", "http://nas.local"),
    ])
    func cleans(input: String, expected: String) throws {
        #expect(try ServerAddress(input).url.absoluteString == expected)
    }

    @Test func rejects() {
        #expect(throws: ServerAddress.Problem.empty) { try ServerAddress("  ") }
        #expect(throws: ServerAddress.Problem.malformed) { try ServerAddress("cloud") }
        #expect(throws: ServerAddress.Problem.malformed) { try ServerAddress("ftp://a.com") }
        #expect(throws: ServerAddress.Problem.malformed) { try ServerAddress("https://me:pw@a.com") }
        #expect(throws: ServerAddress.Problem.insecureRemote) { try ServerAddress("http://a.com") }
        // 看着像局域网，其实是公网域名。
        #expect(throws: ServerAddress.Problem.insecureRemote) { try ServerAddress("http://10.0.0.example.com") }
        #expect(throws: ServerAddress.Problem.insecureRemote) { try ServerAddress("http://172.32.0.1") }
    }

    @Test func sameOrigin() throws {
        let server = try ServerAddress("https://cloud.example.com")
        #expect(server.isSameOrigin(URL(string: "https://cloud.example.com:443/api")!))
        #expect(!server.isSameOrigin(URL(string: "http://cloud.example.com/api")!))
        #expect(!server.isSameOrigin(URL(string: "https://s3.example.com/x")!))
    }

    @Test func versions() throws {
        let pro = try #require(ServerVersion("4.6.0-pro"))
        #expect(pro.isPro && pro.isSupported && !pro.mayHaveFileEvents)
        #expect(try #require(ServerVersion("4.20.0")) > ServerVersion(4, 6, 0))
        #expect(try #require(ServerVersion("4.20.0")).mayHaveFileEvents)
        #expect(try !#require(ServerVersion("4.5.1")).isSupported)
        #expect(ServerVersion("hello") == nil)
    }
}

@Suite struct URITests {
    @Test func roundTrip() throws {
        let uri = try #require(CloudreveURI("cloudreve://my/%E7%85%A7%E7%89%87/a%20b%2Bc%3F.txt"))
        #expect(uri.path == ["照片", "a b+c?.txt"])
        #expect(uri.string == "cloudreve://my/%E7%85%A7%E7%89%87/a%20b%2Bc%3F.txt")
        #expect(uri.parent == CloudreveURI.my.appending("照片"))
        #expect(CloudreveURI("cloudreve://my/") == .my)
        #expect(CloudreveURI("https://a.com") == nil)
    }

    @Test func slashInNameStaysOneSegment() {
        let uri = CloudreveURI.my.appending("a/b")
        #expect(uri.string == "cloudreve://my/a%2Fb")
        #expect(CloudreveURI(uri.string) == uri)
    }

    @Test func sharePassword() throws {
        let uri = try #require(CloudreveURI("cloudreve://VoMFL:2rje2bdj@share/folder"))
        #expect(uri.user == "VoMFL:2rje2bdj" && uri.fileSystem == "share" && uri.path == ["folder"])
        #expect(uri.string == "cloudreve://VoMFL:2rje2bdj@share/folder")
    }

    @Test func search() {
        #expect(CloudreveURI.my.searching("报告 1").string == "cloudreve://my?case_folding=true&name=%E6%8A%A5%E5%91%8A%201")
    }
}
