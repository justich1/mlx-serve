import Foundation
import Network

struct AppBridgeRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    enum Invalid: Error { case framing }
    static let maxHeader = 16 * 1024
    static let maxBody = 64 * 1024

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
              let n = Int(headers["content-length"] ?? "0"), n >= 0, n <= maxBody else { throw Invalid.framing }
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
    let listenAddress: String?
    let trustedProxyAddresses: [String]?

    init(token: String, allowedOrigins: [String], allowTurns: Bool,
         listenAddress: String? = nil, trustedProxyAddresses: [String]? = nil) {
        self.token = token
        self.allowedOrigins = allowedOrigins
        self.allowTurns = allowTurns
        self.listenAddress = listenAddress
        self.trustedProxyAddresses = trustedProxyAddresses
    }

    var bindAddress: String { listenAddress ?? "127.0.0.1" }

    // Only canonical IPv4 literals: no DNS, CIDR, wildcard or public bind.
    private static func ipv4(_ value: String) -> [UInt8]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let bytes = parts.compactMap { part -> UInt8? in
            guard let byte = UInt8(part), String(byte) == String(part) else { return nil }
            return byte
        }
        return bytes.count == 4 ? bytes : nil
    }

    private static func privateAddress(_ a: [UInt8]) -> Bool {
        guard a.count == 4 else { return false }
        return a[0] == 10 || (a[0] == 172 && (16...31).contains(a[1])) ||
               (a[0] == 192 && a[1] == 168) || (a[0] == 100 && (64...127).contains(a[1]))
    }

    private static func validOrigin(_ value: String) -> Bool {
        guard !value.contains("\r"), !value.contains("\n"),
              let url = URLComponents(string: value), let host = url.host, !host.isEmpty,
              url.path.isEmpty, url.query == nil, url.fragment == nil, url.user == nil, url.password == nil else { return false }
        return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    var isValid: Bool {
        guard token.count == 64,
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !allowedOrigins.isEmpty, allowedOrigins.allSatisfy(Self.validOrigin) else { return false }
        if bindAddress == "127.0.0.1" { return trustedProxyAddresses?.isEmpty ?? true }
        guard let bind = Self.ipv4(bindAddress), Self.privateAddress(bind),
              let peers = trustedProxyAddresses, !peers.isEmpty,
              peers.allSatisfy({ Self.ipv4($0).map(Self.privateAddress) ?? false }),
              allowedOrigins.contains(where: { $0.hasPrefix("https://") }) else { return false }
        return true
    }

    func allowsPeer(_ bytes: [UInt8]) -> Bool {
        guard isValid else { return false }
        if bindAddress == "127.0.0.1" { return bytes.count == 4 && bytes[0] == 127 }
        // Use the accepted TCP peer, not an X-Forwarded-For header supplied by a caller.
        return (trustedProxyAddresses ?? []).contains { Self.ipv4($0) == bytes }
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
        let hosts = ["127.0.0.1:11235", "localhost:11235", bindAddress + ":11235"]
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

/// One bounded HTTP request per connection on loopback or an explicitly configured private proxy interface.
@MainActor
final class AppBridgeHTTPServer {
    private var listener: NWListener?
    private var api: AppBridgeLiveAPI?
    private let queue = DispatchQueue(label: "mlx.app-bridge", qos: .utility)

    func start(appState: AppState) {
        guard listener == nil, let config = AppBridgeConfiguration.load() else { return }
        let parameters = NWParameters.tcp
        let port = NWEndpoint.Port(rawValue: 11235)!
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(config.bindAddress), port: port)
        do {
            let listener = try NWListener(using: parameters, on: port)
            let api = AppBridgeLiveAPI(appState: appState, allowTurns: config.allowTurns)
            self.api = api
            self.listener = listener
            let queue = self.queue
            listener.newConnectionHandler = { connection in
                guard case .hostPort(let host, _) = connection.endpoint,
                      case .ipv4(let address) = host, config.allowsPeer(Array(address.rawValue)) else {
                    connection.cancel()
                    return
                }
                let request = AppBridgeConnection(connection: connection, queue: queue, config: config) { request in
                    await api.handle(request)
                }
                request.start()
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { print("[AppBridge] Listener failed: \(error)") }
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
    private let handler: (AppBridgeRequest) async -> AppBridgeResponse
    private var buffer = Data()
    private var finished = false

    init(connection: NWConnection, queue: DispatchQueue, config: AppBridgeConfiguration,
         handler: @escaping (AppBridgeRequest) async -> AppBridgeResponse) {
        self.connection = connection
        self.queue = queue
        self.config = config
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
                    if status != 200 {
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
        let reason = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 415: "Unsupported Media Type", 500: "Internal Server Error", 503: "Service Unavailable"][response.status] ?? "Error"
        var header = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        if let origin {
            header += "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: X-App-Bridge-Key, Authorization, Content-Type\r\n"
        }
        var wire = Data((header + "\r\n").utf8)
        wire.append(response.body)
        connection.send(content: wire, completion: .contentProcessed { _ in self.connection.cancel() })
    }
}
