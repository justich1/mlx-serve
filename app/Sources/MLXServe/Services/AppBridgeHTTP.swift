import Foundation
import Network
import CommonCrypto
import Security

struct AppBridgeRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    enum Invalid: Error { case framing }
    static let maxHeader = 16 * 1024
    static let maxBody = 64 * 1024
    static let maxTurnBody = 12 * 1024 * 1024

    static func bodyLimit(method: String, path: String) -> Int {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if method == "POST", parts.count == 6, parts[1] == "app", parts[2] == "v1",
           parts[3] == "chats", UUID(uuidString: String(parts[4])) != nil, parts[5] == "turns" {
            return maxTurnBody
        }
        return maxBody
    }

    static func parse(_ data: Data) throws -> Self? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > maxHeader { throw Invalid.framing }
            return nil
        }
        guard split.lowerBound <= maxHeader,
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { throw Invalid.framing }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1",
              first[1].hasPrefix("/app/v1/"), !first[1].contains("?"), !first[1].contains("#") else { throw Invalid.framing }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw Invalid.framing }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  headers[name] == nil else { throw Invalid.framing }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.utf8.contains(where: { $0 < 32 || $0 == 127 }) else { throw Invalid.framing }
            headers[name] = value
        }
        guard headers["transfer-encoding"] == nil, headers["host"] != nil,
              let n = Int(headers["content-length"] ?? "0"), n >= 0, n <= bodyLimit(method: String(first[0]), path: String(first[1])) else { throw Invalid.framing }
        let size = data.count - split.upperBound
        guard size <= n else { throw Invalid.framing }
        guard size == n else { return nil }
        return Self(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(data[split.upperBound...]))
    }
}

struct AppBridgeConfiguration: Decodable {
    let token: String
    let allowedOrigins: [String]
    let allowTurns: Bool
    // Optional additional project folders approved locally by the Mac owner.
    var downloadRoots: [String]? = nil
    // Explicitly shared project directories, including unlinked files.
    var libraryRoots: [String]? = nil
    // Legacy private-interface settings in existing JSON are ignored.
    var bindAddress: String { "127.0.0.1" }

    private static func validOrigin(_ value: String) -> Bool {
        guard !value.contains("\r"), !value.contains("\n"),
              let url = URLComponents(string: value), let host = url.host, !host.isEmpty,
              url.path.isEmpty, url.query == nil, url.fragment == nil, url.user == nil, url.password == nil else { return false }
        return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    var isValid: Bool {
        token.count == 64 &&
            token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) &&
            !allowedOrigins.isEmpty && allowedOrigins.allSatisfy(Self.validOrigin)
    }

    func allowsPeer(_ bytes: [UInt8]) -> Bool {
        isValid && bytes.count == 4 && bytes[0] == 127
    }

    static func load() -> Self? {
        let path = NSString(string: "~/.mlx-serve/app-bridge.json").expandingTildeInPath
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let permissions = attrs[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.intValue <= 16 * 1024,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count <= 16 * 1024,
              let config = try? JSONDecoder().decode(Self.self, from: data), config.isValid else { return nil }
        return config
    }

    private func originAllowed(_ origin: String?) -> Bool {
        guard let origin else { return true }
        return allowedOrigins.contains(origin) && Self.validOrigin(origin)
    }

    func authorize(_ request: AppBridgeRequest) -> Int {
        let hosts = ["127.0.0.1:11235", "localhost:11235"]
        guard isValid, hosts.contains(request.headers["host"] ?? ""), originAllowed(request.headers["origin"]) else { return 403 }
        if request.method == "OPTIONS" { return request.headers["origin"] != nil ? 204 : 403 }
        // Dedicated header coexists with the reverse proxy's own HTTP Basic/session auth.
        // Old local clients that sent a Bearer token continue to work.
        let key = request.headers["x-app-bridge-key"] ?? request.headers["authorization"].flatMap {
            $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil
        } ?? ""
        let expected = Array(token.utf8)
        let actual = Array(key.utf8)
        guard expected.count == actual.count else { return 401 }
        let difference = zip(expected, actual).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        return difference == 0 ? 200 : 401
    }
}

/// Only a salted verifier is persisted. Session keys are random and never stored on disk.
enum AppBridgePassword {
    static let defaultsKey = "appBridgePasswordVerifier"
    static func random(_ count: Int) -> Data? {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return status == errSecSuccess ? bytes : nil
    }
    static func validPassword(_ password: String) -> Bool {
        password.count >= 12 && password.utf8.count <= 256 &&
            !(password.utf8.count == 64 && password.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
    }
    private static func derive(_ password: String, salt: Data) -> Data? {
        let bytes = Array(password.utf8CString)
        var output = Data(count: 32)
        let status = bytes.withUnsafeBufferPointer { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                output.withUnsafeMutableBytes { result in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress, bytes.count - 1,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        result.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        return status == kCCSuccess ? output : nil
    }
    static func verifier(for password: String) -> Data? {
        guard validPassword(password), let salt = random(16), let digest = derive(password, salt: salt) else { return nil }
        return salt + digest
    }
    static func matches(_ password: String, _ verifier: Data) -> Bool {
        guard verifier.count == 48, password.utf8.count <= 256,
              let digest = derive(password, salt: Data(verifier.prefix(16))) else { return false }
        return zip(digest, verifier.suffix(32)).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// All calls are serialized on the bridge's network queue. A verifier change revokes every session.
final class AppBridgePasswordAuth {
    private let defaults: UserDefaults
    private let clock: () -> TimeInterval
    private var verifier: Data?
    private var sessions: [String: TimeInterval] = [:]
    private var failures = 0
    private var nextAttempt: TimeInterval = 0

    init(defaults: UserDefaults = .standard, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.defaults = defaults
        self.clock = clock
    }
    private func refresh() {
        let current = defaults.data(forKey: AppBridgePassword.defaultsKey)
        if current != verifier {
            verifier = current
            sessions.removeAll()
            failures = 0
            nextAttempt = 0
        }
        let now = clock()
        sessions = sessions.filter { $0.value > now }
    }
    func valid(_ token: String) -> Bool {
        refresh()
        return sessions[token] != nil
    }
    func logout(_ token: String) { sessions.removeValue(forKey: token) }
    func login(password: String) -> AppBridgeResponse {
        refresh()
        guard let verifier, verifier.count == 48 else { return .init(status: 401, body: Data()) }
        let now = clock()
        guard now >= nextAttempt else { return .init(status: 429, body: Data()) }
        nextAttempt = now + 1
        guard AppBridgePassword.matches(password, verifier) else {
            failures += 1
            if failures >= 5 { nextAttempt = now + 30; failures = 0 }
            return .init(status: 401, body: Data())
        }
        failures = 0
        guard let random = AppBridgePassword.random(32) else { return .init(status: 500, body: Data()) }
        let token = random.map { String(format: "%02x", $0) }.joined()
        if sessions.count >= 64, let oldest = sessions.min(by: { $0.value < $1.value })?.key { sessions.removeValue(forKey: oldest) }
        sessions[token] = now + 86400
        return .init(status: 200, body: Data("{\"token\":\"\(token)\"}".utf8))
    }
}

/// One bounded HTTP request per connection on loopback.
@MainActor
final class AppBridgeHTTPServer {
    private var listener: NWListener?
    private var api: AppBridgeLiveAPI?
    private let queue = DispatchQueue(label: "mlx.app-bridge", qos: .utility)

    // Network.framework takes the address and port from requiredLocalEndpoint.
    // Supplying the port a second time to NWListener's initializer can fail with EINVAL.
    nonisolated static func makeLoopbackListener(port: NWEndpoint.Port) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port)
        return try NWListener(using: parameters)
    }

    func start(appState: AppState) {
        guard listener == nil else { return }
        guard let config = AppBridgeConfiguration.load() else {
            print("[AppBridge] Disabled or invalid configuration at ~/.mlx-serve/app-bridge.json")
            return
        }
        let port = NWEndpoint.Port(rawValue: 11235)!
        do {
            let listener = try Self.makeLoopbackListener(port: port)
            let api = AppBridgeLiveAPI(appState: appState, allowTurns: config.allowTurns, downloadRoots: config.downloadRoots ?? [], libraryRoots: config.libraryRoots ?? [])
            self.api = api
            self.listener = listener
            let queue = self.queue
            let passwordAuth = AppBridgePasswordAuth()
            listener.newConnectionHandler = { connection in
                guard case .hostPort(let host, _) = connection.endpoint,
                      case .ipv4(let address) = host, config.allowsPeer(Array(address.rawValue)) else {
                    connection.cancel()
                    return
                }
                let request = AppBridgeConnection(connection: connection, queue: queue, config: config, passwordAuth: passwordAuth) { request in
                    await api.handle(request)
                }
                request.start()
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    guard let listener else { return }
                    guard listener.port == port else {
                        print("[AppBridge] Refusing unexpected listener port")
                        listener.cancel()
                        return
                    }
                    print("[AppBridge] Listening on 127.0.0.1:\(port.rawValue)")
                case .failed(let error):
                    print("[AppBridge] Listener failed: \(error)")
                default:
                    break
                }
            }
            listener.start(queue: queue)
        } catch { print("[AppBridge] Could not start listener: \(error)") }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        api = nil
    }
}

private final class AppBridgeConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let config: AppBridgeConfiguration
    private let passwordAuth: AppBridgePasswordAuth
    private let handler: (AppBridgeRequest) async -> AppBridgeResponse
    private var buffer = Data()
    private var finished = false

    init(connection: NWConnection, queue: DispatchQueue, config: AppBridgeConfiguration, passwordAuth: AppBridgePasswordAuth,
         handler: @escaping (AppBridgeRequest) async -> AppBridgeResponse) {
        self.connection = connection
        self.queue = queue
        self.config = config
        self.passwordAuth = passwordAuth
        self.handler = handler
    }

    func start() {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.connection.cancel()
        }
        queue.asyncAfter(deadline: .now() + 60) { [weak self] in self?.connection.cancel() }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, complete, error in
            guard !self.finished else { return }
            if let data { self.buffer.append(data) }
            do {
                if let request = try AppBridgeRequest.parse(self.buffer) {
                    self.finished = true
                    let status = self.config.authorize(request)
                    let origin = request.headers["origin"]
                    let key = request.headers["x-app-bridge-key"] ?? ""
                    // Only the login exchange may pass without a key, and only from an approved origin.
                    if request.method == "POST", request.path == "/app/v1/auth/login", status != 403 {
                        struct Login: Decodable { let password: String }
                        guard origin != nil, request.headers["content-type"] == "application/json",
                              let input = try? JSONDecoder().decode(Login.self, from: request.body) else {
                            self.send(.init(status: 400, body: Data()), origin: origin); return
                        }
                        self.send(self.passwordAuth.login(password: input.password), origin: origin)
                        return
                    }
                    if status != 200 && !(status == 401 && self.passwordAuth.valid(key)) {
                        let response = AppBridgeResponse(status: status, body: Data(), contentType: "application/json")
                        self.send(response, origin: status == 403 ? nil : request.headers["origin"])
                        return
                    }
                    guard request.method == "GET" || request.method == "POST" else {
                        self.send(.init(status: 405, body: Data()), origin: request.headers["origin"]); return
                    }
                    guard request.method != "POST" || request.headers["content-type"] == "application/json" else {
                        self.send(.init(status: 415, body: Data()), origin: request.headers["origin"]); return
                    }
                    if request.method == "POST", request.path == "/app/v1/auth/logout" {
                        self.passwordAuth.logout(key)
                        self.send(.init(status: 200, body: Data("{}".utf8)), origin: origin)
                        return
                    }
                    Task {
                        let response = await self.handler(request)
                        self.queue.async { self.send(response, origin: request.headers["origin"]) }
                    }
                } else if complete || error != nil { self.connection.cancel() }
                else { self.receive() }
            } catch {
                self.finished = true
                self.send(.init(status: 400, body: Data()), origin: nil)
            }
        }
    }

    private func send(_ response: AppBridgeResponse, origin: String?) {
        let reason = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 415: "Unsupported Media Type", 429: "Too Many Requests", 500: "Internal Server Error", 503: "Service Unavailable"][response.status] ?? "Error"
        var header = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        if let origin {
            header += "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: X-App-Bridge-Key, Authorization, Content-Type\r\n"
        }
        var wire = Data((header + "\r\n").utf8)
        wire.append(response.body)
        connection.send(content: wire, completion: .contentProcessed { _ in self.connection.cancel() })
    }
}
