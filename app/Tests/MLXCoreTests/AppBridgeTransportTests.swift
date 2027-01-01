import XCTest
@testable import MLXCore

final class AppBridgeTransportTests: XCTestCase {
    func testRequestParsingAndFraming() throws {
        let header = "POST /app/v1/chats HTTP/1.1\r\nHost: 127.0.0.1:11235\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n"
        XCTAssertNil(try AppBridgeRequest.parse(Data(header.utf8)))
        let req = try XCTUnwrap(AppBridgeRequest.parse(Data((header + "{}").utf8)))
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.path, "/app/v1/chats")
        XCTAssertEqual(req.body, Data("{}".utf8))
        XCTAssertThrowsError(try AppBridgeRequest.parse(Data((header + "{}GET").utf8)))
        XCTAssertThrowsError(try AppBridgeRequest.parse(Data("GET /app/v1/chats HTTP/1.1\r\nHost: localhost:11235\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        XCTAssertThrowsError(try AppBridgeRequest.parse(Data("GET /app/v1/chats HTTP/1.1\r\nHost: localhost:11235\r\nHost: evil.test\r\n\r\n".utf8)))
    }

    func testSeparateTokenAndExactOrigin() throws {
        let token = String(repeating: "a", count: 64)
        let cfg = AppBridgeConfiguration(token: token, allowedOrigins: ["http://localhost:11234"], allowTurns: false)
        func request(_ origin: String, _ key: String, host: String = "localhost:11235") throws -> AppBridgeRequest {
            try XCTUnwrap(AppBridgeRequest.parse(Data("GET /app/v1/chats HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin)\r\nAuthorization: Bearer \(key)\r\n\r\n".utf8)))
        }
        XCTAssertEqual(cfg.authorize(try request("http://localhost:11234", token)), 200)
        XCTAssertEqual(cfg.authorize(try request("http://localhost:11234", "inference-key")), 401)
        XCTAssertEqual(cfg.authorize(try request("http://evil.test", token)), 403)
        XCTAssertEqual(cfg.authorize(try request("http://localhost:11234", token, host: "evil.test:11235")), 403)
    }

    func testExplicitVPNProxyPeerAndSeparateHeader() throws {
        let token = String(repeating: "a", count: 64)
        let config = AppBridgeConfiguration(token: token, allowedOrigins: ["https://studio.example.test"], allowTurns: true,
                                            listenAddress: "100.72.1.5", trustedProxyAddresses: ["100.72.1.9"])
        XCTAssertTrue(config.isValid)
        XCTAssertEqual(config.bindAddress, "100.72.1.5")
        XCTAssertTrue(config.allowsPeer([100, 72, 1, 9]))
        XCTAssertFalse(config.allowsPeer([100, 72, 1, 10]))
        XCTAssertFalse(config.allowsPeer([127, 0, 0, 1]))
        func request(origin: String, key: String, host: String = "100.72.1.5:11235") throws -> AppBridgeRequest {
            try XCTUnwrap(AppBridgeRequest.parse(Data("GET /app/v1/chats HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin)\r\nAuthorization: Basic cHJveHk=\r\nX-App-Bridge-Key: \(key)\r\n\r\n".utf8)))
        }
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: token)), 200)
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: "wrong")), 401)
        XCTAssertEqual(config.authorize(try request(origin: "https://wrong.example.test", key: token)), 403)
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: token, host: "wrong.example.test")), 403)
        XCTAssertFalse(AppBridgeConfiguration(token: token, allowedOrigins: ["https://studio.example.test"], allowTurns: true, listenAddress: "0.0.0.0", trustedProxyAddresses: ["100.72.1.9"]).isValid)
        XCTAssertFalse(AppBridgeConfiguration(token: token, allowedOrigins: ["https://studio.example.test"], allowTurns: true, listenAddress: "100.72.1.5").isValid)
        XCTAssertFalse(AppBridgeConfiguration(token: token, allowedOrigins: ["http://studio.example.test"], allowTurns: true, listenAddress: "100.72.1.5", trustedProxyAddresses: ["100.72.1.9"]).isValid)
        XCTAssertTrue(AppBridgeConfiguration(token: token, allowedOrigins: ["http://localhost:11234"], allowTurns: false).allowsPeer([127, 0, 0, 1]))
    }

    func testLibraryDoesNotFollowSymlinksOrAcceptPaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let media = root.appendingPathComponent("media")
        let day = media.appendingPathComponent("2027-01-02")
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let visible = day.appendingPathComponent("image.png")
        let secret = root.appendingPathComponent("secret.png")
        try Data([1]).write(to: visible)
        try Data([2]).write(to: secret)
        try fm.createSymbolicLink(at: day.appendingPathComponent("escape.png"), withDestinationURL: secret)
        let files = AppBridgeLibrary.catalog(mediaRoots: ["images": media.path], attachmentPaths: [], attachmentRoot: root.appendingPathComponent("attachments").path)
        XCTAssertEqual(files.map(\.name), ["image.png"])
        XCTAssertNil(AppBridgeLibrary.file(id: secret.path, in: files))
        XCTAssertEqual(AppBridgeLibrary.file(id: try XCTUnwrap(files.first).id, in: files)?.body, Data([1]))
    }
}
