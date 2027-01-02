import XCTest
import Network
@testable import MLXCore

final class AppBridgeTransportTests: XCTestCase {
    func testConstructLoopbackListenerWithFixedPort() throws {
        // Constructing the actual native listener catches incompatible port/endpoint parameters.
        // Do not start it on the production port while another app may be running.
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: 11235))
        let listener = try AppBridgeHTTPServer.makeLoopbackListener(port: port)
        defer { listener.cancel() }
        XCTAssertEqual(listener.parameters.requiredLocalEndpoint, .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port))
    }

    func testWebToolAutoApprovalIsLocalOptInAndRespectsAgentPolicy() throws {
        let suite = "AppBridgeApprovalTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func allowed(_ writable: Bool = true, _ asksEveryTime: Bool = false) -> Bool {
            AppBridgeToolApproval.allowsAutomaticApproval(allowTurns: writable,
                agentAsksEveryTime: asksEveryTime, defaults: defaults)
        }

        XCTAssertFalse(allowed(), "New installs require approval")
        defaults.set(true, forKey: AppBridgeToolApproval.defaultsKey)
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(false), "A read-only bridge cannot approve tools")
        XCTAssertFalse(allowed(true, true), "An agent that explicitly asks every time still asks")
        defaults.set(false, forKey: AppBridgeToolApproval.defaultsKey)
        XCTAssertFalse(allowed(), "Disabling in Settings applies to subsequent calls")
    }

    func testAttachmentTurnLimitsAndNativeTextPreamble() throws {
        let path = "/app/v1/chats/01234567-89ab-cdef-0123-456789abcdef/turns"
        XCTAssertGreaterThan(AppBridgeRequest.bodyLimit(method: "POST", path: path), AppBridgeRequest.maxBody)
        XCTAssertEqual(AppBridgeRequest.bodyLimit(method: "POST", path: "/app/v1/chats"), AppBridgeRequest.maxBody)
        XCTAssertEqual(AppBridgeRequest.bodyLimit(method: "GET", path: path), AppBridgeRequest.maxBody)
        let upload = AppBridgeAttachment(name: "notes.txt", data: Data("hello".utf8))
        let prepared = try AppBridgeAttachment.prepare([upload])
        XCTAssertEqual(prepared.preamble, TextAttachment.block(name: "notes.txt", text: "hello"))
        XCTAssertTrue(prepared.images.isEmpty)
        XCTAssertThrowsError(try AppBridgeAttachment.prepare([.init(name: "../notes.txt", data: Data("hello".utf8))]))
        XCTAssertThrowsError(try AppBridgeAttachment.prepare([.init(name: "notes.txt", data: Data([0, 1]))]))
        XCTAssertThrowsError(try AppBridgeAttachment.prepare(Array(repeating: upload, count: 9)))
    }

    func testPasswordSessionsExpireRevokeAndInvalidateOnPasswordChange() throws {
        let suite = "AppBridgePasswordTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now: TimeInterval = 100
        let auth = AppBridgePasswordAuth(defaults: defaults, clock: { now })
        let password = "a memorable password"
        XCTAssertNil(AppBridgePassword.verifier(for: "short"))
        let verifier = try XCTUnwrap(AppBridgePassword.verifier(for: password))
        XCTAssertNotEqual(verifier, AppBridgePassword.verifier(for: password))
        defaults.set(verifier, forKey: AppBridgePassword.defaultsKey)
        let login = auth.login(password: password)
        XCTAssertEqual(login.status, 200)
        let decoded = try JSONDecoder().decode([String:String].self, from: login.body)
        let token = try XCTUnwrap(decoded["token"])
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(auth.valid(token))
        auth.logout(token)
        XCTAssertFalse(auth.valid(token))
        now += 1
        let next = try JSONDecoder().decode([String:String].self, from: auth.login(password: password).body)
        let second = try XCTUnwrap(next["token"])
        now += 86401
        XCTAssertFalse(auth.valid(second))
        let third = try XCTUnwrap(try JSONDecoder().decode([String:String].self, from: auth.login(password: password).body)["token"])
        defaults.set(try XCTUnwrap(AppBridgePassword.verifier(for: "new memorable password")), forKey: AppBridgePassword.defaultsKey)
        XCTAssertFalse(auth.valid(third))
        for _ in 0..<5 {
            XCTAssertEqual(auth.login(password: password).status, 401)
            now += 1
        }
        XCTAssertEqual(auth.login(password: "new memorable password").status, 429)
        now += 30
        XCTAssertEqual(auth.login(password: "new memorable password").status, 200)
    }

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

    func testLegacyVPNConfigStaysLoopbackAndSeparateHeaderWorks() throws {
        let token = String(repeating: "a", count: 64)
        let json = """
        {"token":"\(token)","allowedOrigins":["https://studio.example.test"],"allowTurns":true,
         "listenAddress":"100.72.1.5","trustedProxyAddresses":["100.72.1.9"]}
        """
        let config = try JSONDecoder().decode(AppBridgeConfiguration.self, from: Data(json.utf8))
        XCTAssertTrue(config.isValid)
        XCTAssertEqual(config.bindAddress, "127.0.0.1")
        XCTAssertFalse(config.allowsPeer([100, 72, 1, 9]))
        XCTAssertTrue(config.allowsPeer([127, 0, 0, 1]))
        func request(origin: String, key: String, host: String = "127.0.0.1:11235") throws -> AppBridgeRequest {
            try XCTUnwrap(AppBridgeRequest.parse(Data("GET /app/v1/chats HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin)\r\nAuthorization: Basic cHJveHk=\r\nX-App-Bridge-Key: \(key)\r\n\r\n".utf8)))
        }
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: token)), 200)
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: "wrong")), 401)
        XCTAssertEqual(config.authorize(try request(origin: "https://wrong.example.test", key: token)), 403)
        XCTAssertEqual(config.authorize(try request(origin: "https://studio.example.test", key: token, host: "wrong.example.test")), 403)
    }

    func testLinkedProjectDownloadsAreScopedAndReadActualBytes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let output = project.appendingPathComponent("Shopping List.zip")
        let bytes = Data([0, 255, 42])
        try bytes.write(to: output)
        let secret = root.appendingPathComponent("secret.txt")
        try Data([1]).write(to: secret)
        let hidden = project.appendingPathComponent(".env")
        try Data([2]).write(to: hidden)
        let symlink = project.appendingPathComponent("escape.zip")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: secret)
        let hardlink = project.appendingPathComponent("hardlink.zip")
        try fm.linkItem(at: secret, to: hardlink)
        let good = "[ZIP](sandbox:\(output.path.replacingOccurrences(of: " ", with: "%20")))"
        let text = [
            good, good, "[outside](sandbox:\(secret.path))",
            "[symlink](sandbox:\(symlink.path))", "[hardlink](sandbox:\(hardlink.path))",
            "[hidden](sandbox:\(hidden.path))", "[traversal](sandbox:\(project.path)/../secret.txt)",
            "[directory](sandbox:\(project.path))", "[missing](sandbox:\(project.path)/missing.zip)"
        ].joined(separator: "\n")
        let linked = AppBridgeLibrary.linked(in: text, projectRoots: [project.path], mediaRoots: [:])
        XCTAssertEqual(linked.count, 1)
        let item = try XCTUnwrap(linked.first)
        XCTAssertEqual(item.reference, good)
        XCTAssertEqual(item.file.name, "Shopping List.zip")
        XCTAssertEqual(AppBridgeLibrary.file(id: item.file.id, in: [item.file])?.body, bytes)
        XCTAssertTrue(AppBridgeLibrary.linked(in: good, projectRoots: [], mediaRoots: [:]).isEmpty)
        XCTAssertNil(AppBridgeLibrary.projectRoot("/"))
        XCTAssertNil(AppBridgeLibrary.projectRoot(fm.homeDirectoryForCurrentUser.path))
        // Replacing an approved file with a symlink after cataloging still cannot expose its target.
        try fm.removeItem(at: output)
        try fm.createSymbolicLink(at: output, withDestinationURL: secret)
        XCTAssertNil(AppBridgeLibrary.file(id: item.file.id, in: [item.file]))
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
    func testSharedProjectCatalogIncludesUnlinkedFilesAndPreservesLocation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent("Shared/ShoppingList")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let output = project.appendingPathComponent("result.zip")
        try Data([42]).write(to: output)
        let outside = root.appendingPathComponent("outside.txt")
        try Data([1]).write(to: outside)
        try Data([2]).write(to: project.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at: project.appendingPathComponent("escape"), withDestinationURL: root)
        try fm.linkItem(at: outside, to: project.appendingPathComponent("hardlink"))
        let files = AppBridgeLibrary.projectCatalog(roots: [root.appendingPathComponent("Shared").path])
        XCTAssertEqual(files.entries.map(\.name), ["result.zip"])
        let item = try XCTUnwrap(files.entries.first)
        XCTAssertEqual(Array(item.folderPath.suffix(2)), ["Shared", "ShoppingList"])
        XCTAssertEqual(AppBridgeLibrary.file(id: item.id, in: files.entries)?.body, Data([42]))
        XCTAssertFalse(files.limited)
        XCTAssertTrue(AppBridgeLibrary.projectCatalog(roots: []).entries.isEmpty)
    }

    func testLibraryTrashUsesCatalogVersionAndNeverAcceptsUnsharedFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shared = root.appendingPathComponent("Shared")
        let trash = root.appendingPathComponent("Trash")
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = shared.appendingPathComponent("result.zip")
        let outside = root.appendingPathComponent("private.txt")
        try Data([1]).write(to: file)
        try Data([2]).write(to: outside)
        let entries = AppBridgeLibrary.projectCatalog(roots: [shared.path]).entries
        let item = try XCTUnwrap(entries.first)
        let version = try XCTUnwrap(item.trashVersion)
        XCTAssertEqual(AppBridgeLibrary.trash(id: outside.path, version: version, in: entries, destination: trash).status, 404)
        XCTAssertEqual(AppBridgeLibrary.trash(id: item.id, version: "stale", in: entries, destination: trash).status, 409)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        XCTAssertEqual(AppBridgeLibrary.trash(id: item.id, version: version, in: entries, destination: trash).status, 200)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("result.zip")), Data([1]))
        XCTAssertEqual(try Data(contentsOf: outside), Data([2]))
    }

    func testLibraryTrashRejectsReplacedFilesAndChatOnlyLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shared = root.appendingPathComponent("Shared")
        let trash = root.appendingPathComponent("Trash")
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = shared.appendingPathComponent("result.txt")
        try Data([1]).write(to: file)
        let linked = AppBridgeLibrary.linked(in: "[file](sandbox:\(file.path))", projectRoots: [shared.path], mediaRoots: [:])
        XCTAssertNil(linked.first?.file.trashVersion)
        let entries = AppBridgeLibrary.projectCatalog(roots: [shared.path]).entries
        let item = try XCTUnwrap(entries.first)
        try Data([1,2,3]).write(to: file)
        XCTAssertEqual(AppBridgeLibrary.trash(id: item.id, version: try XCTUnwrap(item.trashVersion), in: entries, destination: trash).status, 409)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

}
