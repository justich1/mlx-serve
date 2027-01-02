import Foundation

/// A Mac-only preference, checked before each tool dispatch so disabling it
/// also protects the remainder of an already running web turn.
enum AppBridgeToolApproval {
    static let defaultsKey = "appBridgeAutomaticallyApproveTools"

    static func allowsAutomaticApproval(allowTurns: Bool, agentAsksEveryTime: Bool,
                                        defaults: UserDefaults = .standard) -> Bool {
        allowTurns && !agentAsksEveryTime && defaults.bool(forKey: defaultsKey)
    }
}

/// Adapts the authenticated HTTP transport to the existing app and turn engine.
@MainActor
final class AppBridgeLiveAPI {
    private weak var appState: AppState?
    private let allowTurns: Bool
    private let downloadRoots: [String]
    private var approvals: [UUID: Approval] = [:]
    private struct Approval: Encodable {
        let id: UUID
        let sessionId: UUID
        let tool: String
        let arguments: String
        let canApprove: Bool
    }
    private struct AgentRow: Encodable { let id: UUID; let name: String }
    private struct Capabilities: Encodable { let version = 1; let capabilities: [String] }
    private struct TurnState: Encodable {
        let active: Bool
        let approvalPending: Bool
        let approvals: [Approval]
    }
    private struct NewChat: Decodable { let agentId: UUID? }
    private struct Turn: Decodable { let text: String; let tools: Bool?; let attachments: [AppBridgeAttachment]? }
    private struct Decision: Decodable { let allow: Bool }
    private struct Created: Encodable { let id: UUID }
    private struct Failure: Encodable { let error: String }
    private struct OK: Encodable { let ok = true }
    private struct Agents: Encodable { let agents: [AgentRow] }
    private struct Files: Encodable { let files: [AppBridgeLibrary.Entry] }

    init(appState: AppState, allowTurns: Bool, downloadRoots: [String] = []) {
        self.appState = appState
        self.allowTurns = allowTurns
        self.downloadRoots = downloadRoots
    }

    private func json(_ status: Int, _ value: some Encodable) -> AppBridgeAPI.Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return .init(status: 500, body: Data()) }
        return .init(status: status, body: data)
    }

    private func fail(_ status: Int, _ code: String) -> AppBridgeAPI.Response {
        json(status, Failure(error: code))
    }

    private func visible(_ app: AppState) -> [ChatSession] {
        app.chatSessions.filter { $0.taskRunId == nil && !$0.isExternalBridge }
    }

    private func projectRoots(_ app: AppState, _ session: ChatSession) -> [String] {
        // Read-only bridges keep their previous generated-media/attachment scope.
        guard allowTurns else { return [] }
        let root = app.sidebarGroups.root(of: session.groupId)
            ?? app.agent(forSession: session.id)?.workingDirectory
            ?? session.workingDirectory ?? ChatSession.defaultWorkingDirectory
        return [root] + downloadRoots
    }

    private func mediaRoots() -> [String: String] {
        ["images": MediaStorage.imagesRoot, "videos": MediaStorage.videosRoot,
         "audio": MediaStorage.audiosRoot, "music": MediaStorage.musicRoot,
         "sound": MediaStorage.soundRoot, "models3d": MediaStorage.models3dRoot]
    }

    func handle(_ request: AppBridgeRequest) async -> AppBridgeAPI.Response {
        guard let app = appState else { return fail(503, "app_unavailable") }
        let path = request.path
        let method = request.method
        if method == "GET" && path == "/app/v1/capabilities" {
            var caps = ["chats.list", "chats.read", "chats.toolCalls", "chats.state", "agents.list", "library.list", "library.download", "chats.downloads"]
            if allowTurns { caps += ["chats.create", "chats.send", "chats.attachments", "chats.stop", "tools.approve"] }
            return json(200, Capabilities(capabilities: caps))
        }
        if method == "GET" && path == "/app/v1/agents" {
            return json(200, Agents(agents: app.agents.allAgents.map { AgentRow(id: $0.id, name: $0.name) }))
        }
        if method == "GET" && (path == "/app/v1/library" || path.hasPrefix("/app/v1/library/")) {
            // Snapshot only paths referenced by ordinary chats before leaving the main actor.
            let attachmentPaths = visible(app).flatMap(\.messages).flatMap { message in
                (message.images ?? []).compactMap(\.path) + (message.audio ?? []).compactMap(\.path)
            }
            let roots = mediaRoots()
            let outputs = visible(app).map { session in
                (roots: projectRoots(app, session), texts: session.messages.filter(AppBridgeAPI.isDownloadMessage).map(\.content))
            }
            let attachmentRoot = AttachmentStore.root
            let downloadId = path == "/app/v1/library" ? nil : String(path.dropFirst("/app/v1/library/".count))
            return await Task.detached(priority: .utility) { () -> AppBridgeResponse in
                var files = AppBridgeLibrary.catalog(mediaRoots: roots, attachmentPaths: attachmentPaths, attachmentRoot: attachmentRoot)
                var known = Set(files.map(\.id))
                for session in outputs {
                    for text in session.texts {
                        for link in AppBridgeLibrary.linked(in: text, projectRoots: session.roots, mediaRoots: roots) {
                            if known.insert(link.file.id).inserted { files.append(link.file) }
                        }
                    }
                }
                files.sort { $0.modifiedAt > $1.modifiedAt }
                if let id = downloadId {
                    return AppBridgeLibrary.file(id: id, in: files) ?? .init(status: 404, body: Data())
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard let data = try? encoder.encode(Files(files: files)) else { return .init(status: 500, body: Data()) }
                return .init(status: 200, body: data)
            }.value
        }
        if method == "POST" && !allowTurns { return fail(403, "read_only") }
        if method == "POST" && path == "/app/v1/chats" {
            guard let body = try? JSONDecoder().decode(NewChat.self, from: request.body),
                  body.agentId == nil || app.agents.agent(id: body.agentId) != nil else { return fail(400, "invalid_agent") }
            let id = app.startChat(withAgent: body.agentId)
            return json(201, Created(id: id))
        }

        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count == 4, parts[2] == "approvals", method == "POST",
           let id = UUID(uuidString: String(parts[3])) {
            guard let entry = approvals[id], app.chatEngine.approvals.pending.contains(where: { $0.id == id }),
                  let decision = try? JSONDecoder().decode(Decision.self, from: request.body) else { return fail(404, "approval_not_found") }
            guard !decision.allow || entry.canApprove else { return fail(403, "approve_on_mac") }
            approvals.removeValue(forKey: id)
            app.chatEngine.approvals.resolve(id, decision.allow ? .allow : .deny)
            return json(200, OK())
        }
        if parts.count == 5, parts[2] == "chats", let id = UUID(uuidString: String(parts[3])),
           let session = visible(app).first(where: { $0.id == id }) {
            let engine = app.chatEngine
            if method == "GET" && parts[4] == "state" {
                let pending = engine.approvals.pending
                let current = approvals.values.filter { item in item.sessionId == id && pending.contains(where: { $0.id == item.id }) }
                return json(200, TurnState(active: engine.activeTurnSessionIds.contains(id),
                                          approvalPending: pending.contains(where: { $0.sessionId == id }),
                                          approvals: Array(current)))
            }
            if method == "POST" && parts[4] == "stop" {
                engine.stop(sessionId: id)
                return json(200, OK())
            }
            if method == "POST" && parts[4] == "turns" {
                guard !engine.activeTurnSessionIds.contains(id) else { return fail(409, "turn_active") }
                guard app.server.status == .running else { return fail(503, "server_not_running") }
                guard let turn = try? JSONDecoder().decode(Turn.self, from: request.body),
                      !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(turn.attachments ?? []).isEmpty else { return fail(400, "empty_message") }
                let prepared: AppBridgeAttachment.Prepared
                do { prepared = try AppBridgeAttachment.prepare(turn.attachments ?? []) }
                catch AppBridgeAttachment.Invalid.limit { return fail(413, "attachment_limit") }
                catch { return fail(400, "attachment_invalid") }
                let images: [ChatImage]?
                do { images = try AppBridgeAttachment.storeImages(prepared.images) }
                catch { return fail(500, "attachment_storage_failed") }
                let text = [prepared.preamble, turn.text.trimmingCharacters(in: .whitespacesAndNewlines)]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n")
                let resolved = app.resolvedAgentSettings(agentId: session.agentId,
                    toolsEnabled: turn.tools ?? (session.mode == .agent),
                    mcpEnabled: session.useMCP, thinkingEnabled: session.enableThinking,
                    autoApprove: false, workingDirectory: session.workingDirectory,
                    disabledTools: ChatSession.disabledToolKinds(session.disabledTools),
                    reasoningEffort: session.reasoningEffort)
                var config = ChatTurnEngine.TurnConfig.from(resolved, documentIndex: app.documentIndexes[id])
                // Keep the approval callback in the loop: only the local bridge
                // preference can authorize unattended web tool calls.
                config.autoApprove = false
                engine.approvals.rearm(id)
                engine.runTurn(sessionId: id, userText: text, images: images, videos: nil, audio: nil, config: config) { [weak self] tc in
                    guard let self else { return false }
                    if AppBridgeToolApproval.allowsAutomaticApproval(allowTurns: self.allowTurns,
                            agentAsksEveryTime: resolved.asksEveryTime) {
                        return true
                    }
                    var approvalId: UUID?
                    let result = await engine.approvals.request(tc, for: id) { pendingId in
                        approvalId = pendingId
                        self.approvals[pendingId] = Approval(id: pendingId, sessionId: id, tool: tc.name,
                            arguments: String(tc.rawArguments.prefix(8192)), canApprove: tc.rawArguments.count <= 8192)
                    }
                    if let approvalId { self.approvals.removeValue(forKey: approvalId) }
                    return result
                }
                return json(202, OK())
            }
        }
        if method == "GET", parts.count == 4, parts[2] == "chats",
           let id = UUID(uuidString: String(parts[3])),
           let session = visible(app).first(where: { $0.id == id }) {
            let roots = projectRoots(app, session)
            let media = mediaRoots()
            let texts = session.messages.filter(AppBridgeAPI.isDownloadMessage).map { ($0.id, $0.content) }
            let downloads = await Task.detached(priority: .utility) {
                var found: [UUID: [AppBridgeLibrary.Linked]] = [:]
                for (id, text) in texts {
                    let links = AppBridgeLibrary.linked(in: text, projectRoots: roots, mediaRoots: media)
                    if !links.isEmpty { found[id] = links }
                }
                return found
            }.value
            return AppBridgeAPI.handle(method: method, path: path, authorization: .readChats, downloads: downloads) {
                app.chatSessions
            }
        }
        return app.appBridgeResponse(method: method, path: path, authorization: .readChats)
    }
}
