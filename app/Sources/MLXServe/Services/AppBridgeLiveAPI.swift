import Foundation
import CryptoKit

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
    private let libraryRoots: [String]
    private var approvals: [UUID: Approval] = [:]
    private struct Approval: Encodable {
        let id: UUID
        let sessionId: UUID
        let tool: String
        let arguments: String
        let canApprove: Bool
    }
    private struct AgentRow: Encodable {
        let id: UUID
        let name: String
        let modelLocked: Bool
        let pinnedModelId: String?
    }
    struct ProcessRow: Encodable {
        let handle: String
        let pid: Int32
        let command: String
        let sessionId: UUID
        let sessionTitle: String
        let startedAt: Date
        let sandboxed: Bool
    }
    private struct Processes: Encodable { let processes: [ProcessRow] }

    static func activeProcesses(_ processes: [ManagedProcess], sessions: [ChatSession]) -> [ProcessRow] {
        let titles = Dictionary(sessions.filter { $0.taskRunId == nil && !$0.isExternalBridge }
            .map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return processes.compactMap { process -> ProcessRow? in
            guard process.status.isAlive, let id = process.sessionId, let title = titles[id] else { return nil }
            return ProcessRow(handle: process.handle, pid: process.pid,
                command: String(process.command.prefix(4096)), sessionId: id,
                sessionTitle: title, startedAt: process.startedAt, sandboxed: process.isSandboxed)
        }.sorted { $0.startedAt > $1.startedAt }
    }

    private struct ModelRow: Encodable {
        let id: String
        let name: String
        let detail: String
        let loaded: Bool
    }
    private struct Models: Encodable {
        let models: [ModelRow]
        let selected: String?
        let loading: Bool
        let active: Bool
        let loadedName: String?
    }
    private struct ModelPick: Decodable { let id: String; let sessionId: UUID?; let agentId: UUID? }
    private struct Rename: Decodable { let title: String }
    private struct Delete: Decodable { let confirm: Bool }
    private struct Trash: Decodable { let confirm: Bool; let version: String }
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
    private struct Files: Encodable { let files: [AppBridgeLibrary.Entry]; let limited: Bool; let projectFoldersEnabled: Bool }

    init(appState: AppState, allowTurns: Bool, downloadRoots: [String] = [], libraryRoots: [String] = []) {
        self.appState = appState
        self.allowTurns = allowTurns
        self.downloadRoots = downloadRoots
        self.libraryRoots = allowTurns ? libraryRoots : []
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

    private func modelRows(_ app: AppState) -> [ModelPaletteRow] {
        ModelPalette.rows(local: app.localModels, lan: app.server.allModels, served: app.server.allModels,
                          selectedPath: app.selectedModelPath, serverStatus: app.server.status)
    }

    /// The client never supplies a local file path; a pick must match a
    /// currently installed or advertised row of the native model palette.
    static func modelID(_ tag: String) -> String {
        SHA256.hash(data: Data(tag.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func pinnedTag(_ pin: String?, choices: [String]) -> String? {
        guard let pin, !pin.isEmpty else { return nil }
        if choices.contains(pin) { return pin }
        let lan = ChatModelSelection.tag(localPath: "", lanChatModelId: pin)
        return choices.contains(lan) ? lan : nil
    }

    private func agentRows(_ app: AppState) -> [AgentRow] {
        let tags = modelRows(app).map(\.tag)
        return app.agents.allAgents.map {
            AgentRow(id: $0.id, name: $0.name, modelLocked: $0.modelPath?.isEmpty == false,
                     pinnedModelId: Self.pinnedTag($0.modelPath, choices: tags).map(Self.modelID))
        }
    }

    private func modelLoading(_ app: AppState) -> Bool {
        app.loadingModelPath != nil || app.server.status == .starting
    }

    func handle(_ request: AppBridgeRequest) async -> AppBridgeAPI.Response {
        guard let app = appState else { return fail(503, "app_unavailable") }
        let path = request.path
        let method = request.method
        if method == "GET" && path == "/app/v1/capabilities" {
            var caps = ["chats.list", "chats.read", "chats.toolCalls", "chats.state", "agents.list", "library.list", "library.download", "chats.downloads", "models.list"]
            if allowTurns { caps += ["chats.create", "chats.send", "chats.attachments", "chats.rename", "chats.delete", "models.select", "processes.list", "library.trash", "chats.stop", "tools.approve"] }
            return json(200, Capabilities(capabilities: caps))
        }
        if method == "GET" && path == "/app/v1/agents" {
            return json(200, Agents(agents: agentRows(app)))
        }
        let trashRequest = method == "POST" && path.hasPrefix("/app/v1/library/") && path.hasSuffix("/trash")
        if (method == "GET" && (path == "/app/v1/library" || path.hasPrefix("/app/v1/library/"))) || trashRequest {
            let trashVersion: String?
            if trashRequest {
                guard allowTurns else { return fail(403, "read_only") }
                guard let body = try? JSONDecoder().decode(Trash.self, from: request.body), body.confirm,
                      body.version.count == 64 else { return fail(400, "confirmation_required") }
                trashVersion = body.version
            } else { trashVersion = nil }
            // Snapshot only paths referenced by ordinary chats before leaving the main actor.
            let attachmentPaths = visible(app).flatMap(\.messages).flatMap { message in
                (message.images ?? []).compactMap(\.path) + (message.audio ?? []).compactMap(\.path)
            }
            let roots = mediaRoots()
            let outputs = visible(app).map { session in
                (roots: projectRoots(app, session), texts: session.messages.filter(AppBridgeAPI.isDownloadMessage).map(\.content))
            }
            let attachmentRoot = AttachmentStore.root
            let shared = libraryRoots
            let downloadId = path == "/app/v1/library" ? nil : String(path.dropFirst("/app/v1/library/".count).dropLast(trashRequest ? "/trash".count : 0))
            return await Task.detached(priority: .utility) { () -> AppBridgeResponse in
                var files = AppBridgeLibrary.catalog(mediaRoots: roots, attachmentPaths: attachmentPaths, attachmentRoot: attachmentRoot)
                var known = Set(files.map(\.id))
                let projects = AppBridgeLibrary.projectCatalog(roots: shared)
                for item in projects.entries where known.insert(item.id).inserted { files.append(item) }
                for session in outputs {
                    for text in session.texts {
                        for link in AppBridgeLibrary.linked(in: text, projectRoots: session.roots, mediaRoots: roots) {
                            if known.insert(link.file.id).inserted { files.append(link.file) }
                        }
                    }
                }
                files.sort { $0.modifiedAt > $1.modifiedAt }
                if let id = downloadId {
                    if let version = trashVersion { return AppBridgeLibrary.trash(id: id, version: version, in: files) }
                    return AppBridgeLibrary.file(id: id, in: files) ?? .init(status: 404, body: Data())
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard let data = try? encoder.encode(Files(files: files, limited: projects.limited, projectFoldersEnabled: !shared.isEmpty)) else { return .init(status: 500, body: Data()) }
                return .init(status: 200, body: data)
            }.value
        }
        if method == "GET" && path == "/app/v1/processes" {
            guard allowTurns else { return fail(403, "read_only") }
            if app.processRegistry.hasAliveSandboxed { await app.processRegistry.reapExitedSandboxed() }
            return json(200, Processes(processes: Self.activeProcesses(app.processRegistry.processes, sessions: visible(app))))
        }
        if method == "GET" && path == "/app/v1/models" {
            let tag = app.chatModelTag
            let rows = modelRows(app).map { ModelRow(id: Self.modelID($0.tag),
                name: $0.title, detail: $0.detail, loaded: $0.isLoaded) }
            return json(200, Models(models: rows, selected: tag.isEmpty ? nil : Self.modelID(tag),
                loading: modelLoading(app), active: !app.chatEngine.activeTurnSessionIds.isEmpty,
                loadedName: app.server.chatModelInfo.flatMap { $0.loaded ? $0.name : nil }))
        }
        if method == "POST" && !allowTurns { return fail(403, "read_only") }
        if method == "POST" && path == "/app/v1/models/select" {
            guard let pick = try? JSONDecoder().decode(ModelPick.self, from: request.body),
                  let row = modelRows(app).first(where: { Self.modelID($0.tag) == pick.id }) else { return fail(400, "invalid_model") }
            let agentId: UUID?
            if let id = pick.sessionId {
                guard pick.agentId == nil, let session = visible(app).first(where: { $0.id == id }) else { return fail(404, "not_found") }
                agentId = session.agentId
            } else {
                agentId = pick.agentId
            }
            if let agentId {
                guard let agent = app.agents.agent(id: agentId) else { return fail(400, "invalid_agent") }
                guard agent.modelPath?.isEmpty != false else { return fail(409, "model_locked") }
            }
            guard app.chatEngine.activeTurnSessionIds.isEmpty, !modelLoading(app) else { return fail(409, "model_busy") }
            if row.tag != app.chatModelTag { app.applyChatModelPick(row.tag) }
            return json(200, OK())
        }
        if method == "POST" && path == "/app/v1/chats" {
            guard let body = try? JSONDecoder().decode(NewChat.self, from: request.body),
                  body.agentId == nil || app.agents.agent(id: body.agentId) != nil else { return fail(400, "invalid_agent") }
            if let agentId = body.agentId, let pin = app.agents.agent(id: agentId)?.modelPath, !pin.isEmpty {
                guard let tag = Self.pinnedTag(pin, choices: modelRows(app).map(\.tag)) else { return fail(409, "model_unavailable") }
                if app.chatModelTag != tag {
                    guard app.chatEngine.activeTurnSessionIds.isEmpty, !modelLoading(app) else { return fail(409, "model_busy") }
                }
            }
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
            if method == "POST" && parts[4] == "rename" {
                guard let rename = try? JSONDecoder().decode(Rename.self, from: request.body),
                      !rename.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      rename.title.count <= 100,
                      !rename.title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return fail(400, "invalid_title") }
                app.renameSession(id, to: rename.title)
                return json(200, OK())
            }
            if method == "POST" && parts[4] == "delete" {
                guard let body = try? JSONDecoder().decode(Delete.self, from: request.body), body.confirm else { return fail(400, "confirmation_required") }
                app.deleteSession(id)
                return json(200, OK())
            }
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
                guard !modelLoading(app) else { return fail(409, "model_busy") }
                // A pinned agent must never silently answer with another chat's
                // global model pick. Use the same native picker before starting.
                if let pin = app.agent(forSession: id)?.modelPath, !pin.isEmpty {
                    guard let tag = Self.pinnedTag(pin, choices: modelRows(app).map(\.tag)) else { return fail(409, "model_unavailable") }
                    if app.chatModelTag != tag {
                        guard engine.activeTurnSessionIds.isEmpty else { return fail(409, "model_busy") }
                        app.applyChatModelPick(tag)
                        if modelLoading(app) { return fail(409, "model_busy") }
                    }
                    guard app.chatModelTag == tag else { return fail(409, "model_unavailable") }
                }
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
