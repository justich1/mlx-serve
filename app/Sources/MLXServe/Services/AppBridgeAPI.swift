import Foundation

struct AppBridgeResponse: Sendable {
    let status: Int
    let body: Data
    let contentType: String

    init(status: Int, body: Data, contentType: String = "application/json") {
        self.status = status
        self.body = body
        self.contentType = contentType
    }
}

/// Read-only application API. The transport must authenticate a caller before
/// granting readChats; inference API authentication alone is not that grant.
@MainActor
enum AppBridgeAPI {
    enum Authorization {
        case denied
        case readChats
    }

    typealias Response = AppBridgeResponse

    private struct Failure: Encodable {
        let error: String
    }

    private struct Capabilities: Encodable {
        let version = 1
        let capabilities = ["chats.list", "chats.read", "chats.toolCalls"]
    }

    private struct ChatSummary: Encodable {
        let id: UUID
        let title: String
        let createdAt: Date
        let updatedAt: Date
        let agentId: UUID?
        let groupId: UUID?
        let mode: String

        init(_ chat: ChatSession) {
            id = chat.id
            title = chat.title
            createdAt = chat.createdAt
            updatedAt = chat.updatedAt
            agentId = chat.agentId
            groupId = chat.groupId
            mode = chat.mode.rawValue
        }
    }

    private struct ChatList: Encodable {
        let chats: [ChatSummary]
    }

    /// Only actual calls recorded by the engine, and their matching results.
    /// Bound previews keep polling large terminal output from growing without limit.
    private struct ToolCall: Encodable {
        let id: String
        let name: String
        let arguments: String
        let argumentsTruncated: Bool
        let result: String?
        let resultTruncated: Bool
        let running: Bool

        init(_ call: SerializedToolCall, result: String?, running: Bool) {
            id = call.id
            name = call.name
            arguments = String(decoding: call.arguments.utf8.prefix(8192), as: UTF8.self)
            argumentsTruncated = call.arguments.utf8.count > 8192
            self.result = result.map { String(decoding: $0.utf8.prefix(16384), as: UTF8.self) }
            resultTruncated = (result?.utf8.count ?? 0) > 16384
            self.running = result == nil && running
        }
    }

    private struct Message: Encodable {
        let id: UUID
        let role: String
        let content: String
        let timestamp: Date
        let streaming: Bool
        let imageNames: [String]?
        let downloads: [AppBridgeLibrary.Linked]?
        let toolCalls: [ToolCall]?
        let truncationNotice: TruncationNotice.Notice?
        let errorNotice: ChatErrorNotice?

        init(_ message: ChatMessage, toolCalls: [ToolCall], downloads: [AppBridgeLibrary.Linked]?) {
            id = message.id
            role = message.role.rawValue
            content = message.content
            timestamp = message.timestamp
            streaming = message.isStreaming
            imageNames = message.images?.map { image in
                guard let path = image.path else { return "image" }
                let filename = (path as NSString).lastPathComponent
                let prefix = image.id.uuidString + "_"
                return filename.hasPrefix(prefix) ? String(filename.dropFirst(prefix.count)) : filename
            }
            self.downloads = downloads
            self.toolCalls = toolCalls.isEmpty ? nil : toolCalls
            truncationNotice = message.truncationNotice
            errorNotice = message.errorNotice
        }
    }

    private struct Transcript: Encodable {
        let chat: ChatSummary
        let messages: [Message]
    }

    static func handle(method: String, path: String, authorization: Authorization,
                       downloads: [UUID: [AppBridgeLibrary.Linked]] = [:],
                       sessions: () -> [ChatSession]) -> Response {
        guard case .readChats = authorization else {
            return reply(401, Failure(error: "unauthorized"))
        }
        guard method == "GET" else {
            return reply(405, Failure(error: "method_not_allowed"))
        }
        switch path {
        case "/app/v1/capabilities":
            return reply(200, Capabilities())
        case "/app/v1/chats":
            let chats = persistent(sessions()).map(ChatSummary.init)
            return reply(200, ChatList(chats: chats))
        default:
            let prefix = "/app/v1/chats/"
            guard path.hasPrefix(prefix),
                  let id = UUID(uuidString: String(path.dropFirst(prefix.count))),
                  let chat = persistent(sessions()).first(where: { $0.id == id }) else {
                return reply(404, Failure(error: "not_found"))
            }
            let messages = transcript(chat.messages, downloads: downloads)
            return reply(200, Transcript(chat: ChatSummary(chat), messages: messages))
        }
    }

    static func isDownloadMessage(_ message: ChatMessage) -> Bool {
        message.role == .assistant && !message.isAgentSummary && message.toolCallId == nil &&
            !message.failedRetry && !message.isStreaming && message.content.contains("sandbox:")
    }

    private static func transcript(_ messages: [ChatMessage], downloads: [UUID: [AppBridgeLibrary.Linked]]) -> [Message] {
        messages.indices.compactMap { index in
            let message = messages[index]
            guard (message.role == .user || message.role == .assistant),
                  !message.isAgentSummary, message.toolCallId == nil else { return nil }
            let recorded = message.role == .assistant && !message.failedRetry ? message.toolCalls ?? [] : []
            var calls: [ToolCall] = []
            if !recorded.isEmpty {
                // IDs come from the model and can recur in later rounds.
                // Match results only before the next ordinary message.
                var results: [String: ChatMessage] = [:]
                var running = false
                for item in messages.dropFirst(index + 1) {
                    if !item.isAgentSummary && item.toolCallId == nil &&
                        (item.role == .user || item.role == .assistant) {
                        running = false
                        break
                    }
                    if item.isAgentSummary && item.isStreaming { running = true }
                    if item.role == .system, let id = item.toolCallId {
                        results[id] = item
                    }
                }
                calls = recorded.map { call in
                    let matched: String? = results[call.id].flatMap { item in
                        item.toolName == call.name ? item.content : nil
                    }
                    return ToolCall(call, result: matched, running: running)
                }
            }
            guard !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                  message.isStreaming || !(message.images ?? []).isEmpty || !calls.isEmpty || message.truncationNotice != nil ||
                  message.errorNotice != nil else { return nil }
            return Message(message, toolCalls: calls, downloads: isDownloadMessage(message) ? downloads[message.id] : nil)
        }
    }

    private static func persistent(_ sessions: [ChatSession]) -> [ChatSession] {
        sessions.filter { $0.taskRunId == nil && !$0.isExternalBridge }
    }

    private static func reply(_ status: Int, _ value: some Encodable) -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else {
            return Response(status: 500, body: Data(#"{"error":"encoding_failed"}"#.utf8))
        }
        return Response(status: status, body: data)
    }
}

extension AppState {
    /// Keep the live app as the owner of sessions rather than opening a second
    /// SQLite writer. A later authenticated transport can invoke this entry point.
    func appBridgeResponse(method: String, path: String,
                           authorization: AppBridgeAPI.Authorization) -> AppBridgeAPI.Response {
        AppBridgeAPI.handle(method: method, path: path, authorization: authorization) {
            self.chatSessions
        }
    }
}

