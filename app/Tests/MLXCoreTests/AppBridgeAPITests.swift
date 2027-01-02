import XCTest
@testable import MLXCore

@MainActor
final class AppBridgeAPITests: XCTestCase {
    func testUnauthenticatedRequestDoesNotReadSessions() throws {
        var didRead = false
        let result = AppBridgeAPI.handle(method: "GET", path: "/app/v1/chats",
                                          authorization: .denied) {
            didRead = true
            return []
        }
        XCTAssertEqual(result.status, 401)
        XCTAssertFalse(didRead)
    }

    func testListFiltersTransientChatsAndDoesNotExposePathsOrMessages() throws {
        var chat = ChatSession(title: "Visible")
        chat.workingDirectory = "/private/work"
        chat.messages = [ChatMessage(role: .user, content: "private message")]
        var task = ChatSession(title: "Task")
        task.taskRunId = UUID()
        var external = ChatSession(title: "External")
        external.isExternalBridge = true
        let result = AppBridgeAPI.handle(method: "GET", path: "/app/v1/chats",
                                          authorization: .readChats) { [chat, task, external] }
        XCTAssertEqual(result.status, 200)
        let object = try json(result)
        let rows = try XCTUnwrap(object["chats"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["id"] as? String, chat.id.uuidString)
        XCTAssertEqual(rows.first?["title"] as? String, "Visible")
        XCTAssertNil(rows.first?["messages"])
        XCTAssertNil(rows.first?["workingDirectory"])
        let body = String(decoding: result.body, as: UTF8.self)
        XCTAssertFalse(body.contains("private message"))
        XCTAssertFalse(body.contains("/private/work"))
    }

    func testDetailReturnsOnlyExplicitTranscriptFieldsAndRejectsHiddenSessions() throws {
        var chat = ChatSession()
        var toolSummary = ChatMessage(role: .assistant, content: "internal tool result")
        toolSummary.isAgentSummary = true
        chat.messages = [ChatMessage(role: .system, content: "internal prompt"),
                         toolSummary,
                         ChatMessage(role: .user, content: "Hello"),
                         ChatMessage(role: .assistant, content: "Hi", reasoningContent: "private reasoning")]
        let path = "/app/v1/chats/" + chat.id.uuidString
        let result = AppBridgeAPI.handle(method: "GET", path: path,
                                         authorization: .readChats) { [chat] }
        XCTAssertEqual(result.status, 200)
        let object = try json(result)
        let messages = try XCTUnwrap(object["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["content"] as? String }, ["Hello", "Hi"])
        XCTAssertNil(messages.last?["reasoningContent"])
        XCTAssertNil(messages.last?["toolResults"])
        chat.isExternalBridge = true
        XCTAssertEqual(AppBridgeAPI.handle(method: "GET", path: path,
                                            authorization: .readChats) { [chat] }.status, 404)
    }

    func testToolCallsIncludeBoundedMatchedResultsAndOmitEmptyRows() throws {
        var chat = ChatSession()
        var first = ChatMessage(role: .assistant, content: "")
        first.toolCalls = [
            SerializedToolCall(id: "call", name: "run_command", arguments: "{\"command\":\"gradle --version\"}"),
            SerializedToolCall(id: "pending", name: "list_files", arguments: String(repeating: "x", count: 10000))
        ]
        var progress = ChatMessage(role: .assistant, content: "tool summary")
        progress.isAgentSummary = true
        progress.isStreaming = true
        var output = ChatMessage(role: .system, content: "Gradle 8.7 " + String(repeating: "a", count: 20000))
        output.toolCallId = "call"
        output.toolName = "run_command"
        var hidden = ChatMessage(role: .system, content: "unmatched sensitive output")
        hidden.toolCallId = "unmatched"
        var later = ChatMessage(role: .assistant, content: "")
        // A later round can reuse a model-generated ID; never reuse an old result.
        later.toolCalls = [SerializedToolCall(id: "call", name: "run_command", arguments: "{}")]
        var laterProgress = ChatMessage(role: .assistant, content: "tool summary")
        laterProgress.isAgentSummary = true
        laterProgress.isStreaming = true
        chat.messages = [ChatMessage(role: .system, content: "private prompt"),
                         ChatMessage(role: .assistant, content: ""), first, progress,
                         output, hidden, later, laterProgress]
        let path = "/app/v1/chats/" + chat.id.uuidString
        let result = AppBridgeAPI.handle(method: "GET", path: path, authorization: .readChats) { [chat] }
        let messages = try XCTUnwrap(try json(result)["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        let calls = try XCTUnwrap(messages.first?["toolCalls"] as? [[String: Any]])
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0]["name"] as? String, "run_command")
        XCTAssertTrue((calls[0]["result"] as? String ?? "").hasPrefix("Gradle 8.7"))
        XCTAssertEqual(calls[0]["resultTruncated"] as? Bool, true)
        XCTAssertEqual(calls[0]["running"] as? Bool, false)
        XCTAssertEqual(calls[1]["argumentsTruncated"] as? Bool, true)
        XCTAssertEqual(calls[1]["running"] as? Bool, false)
        let laterCalls = try XCTUnwrap(messages.last?["toolCalls"] as? [[String: Any]])
        XCTAssertNil(laterCalls.first?["result"])
        XCTAssertEqual(laterCalls.first?["running"] as? Bool, true)
        let body = String(decoding: result.body, as: UTF8.self)
        XCTAssertFalse(body.contains("unmatched sensitive output"))
        XCTAssertFalse(body.contains("private prompt"))
        XCTAssertFalse(body.contains("tool summary"))
    }

    func testOnlyCompletedVisibleAssistantMessagesCanOfferDownloads() {
        let text = "[file](sandbox:/project/file.zip)"
        var completed = ChatMessage(role: .assistant, content: text)
        XCTAssertTrue(AppBridgeAPI.isDownloadMessage(completed))
        XCTAssertFalse(AppBridgeAPI.isDownloadMessage(ChatMessage(role: .user, content: text)))
        XCTAssertFalse(AppBridgeAPI.isDownloadMessage(ChatMessage(role: .system, content: text)))
        completed.isStreaming = true
        XCTAssertFalse(AppBridgeAPI.isDownloadMessage(completed))
        completed.isStreaming = false
        completed.isAgentSummary = true
        XCTAssertFalse(AppBridgeAPI.isDownloadMessage(completed))
    }

    func testImageOnlyMessageKeepsFilenameWithoutExposingNativePath() throws {
        var chat = ChatSession()
        var message = ChatMessage(role: .user, content: "")
        var image = ChatImage(data: Data([1]))
        image.path = "/private/attachments/\(image.id.uuidString)_photo.png"
        message.images = [image]
        chat.messages = [message]
        let reply = AppBridgeAPI.handle(method: "GET", path: "/app/v1/chats/" + chat.id.uuidString,
                                        authorization: .readChats) { [chat] }
        let messages = try XCTUnwrap(try json(reply)["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?["imageNames"] as? [String], ["photo.png"])
        XCTAssertFalse(String(decoding: reply.body, as: UTF8.self).contains("/private/attachments"))
    }

    func testNoticesSurviveEmptyAssistantMessages() throws {
        var chat = ChatSession()
        var stopped = ChatMessage(role: .assistant, content: "")
        stopped.truncationNotice = .init(cause: .repetitionLoop, maxTokens: 4096)
        var error = ChatMessage(role: .assistant, content: "")
        error.failedRetry = true
        error.errorNotice = ChatErrorNotice(kind: .contextOverflow, message: "context exceeded",
                                            neededTokens: 9000, contextLength: 8192)
        chat.messages = [stopped, error]
        let result = AppBridgeAPI.handle(method: "GET", path: "/app/v1/chats/" + chat.id.uuidString,
                                         authorization: .readChats) { [chat] }
        let messages = try XCTUnwrap(try json(result)["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        let notice = try XCTUnwrap(messages.first?["truncationNotice"] as? [String: Any])
        XCTAssertEqual(notice["cause"] as? String, "repetitionLoop")
        XCTAssertEqual(notice["maxTokens"] as? Int, 4096)
        let failure = try XCTUnwrap(messages.last?["errorNotice"] as? [String: Any])
        XCTAssertEqual(failure["kind"] as? String, "contextOverflow")
        XCTAssertEqual(failure["neededTokens"] as? Int, 9000)
    }

    func testReadAPIRejectsWritesAndUnknownPathsWithoutReadingSessions() {
        for (method, path, status) in [
            ("POST", "/app/v1/chats", 405),
            ("GET", "/app/v1/unknown", 404),
            ("GET", "/app/v1/chats/not-a-uuid", 404)
        ] {
            let response = AppBridgeAPI.handle(method: method, path: path,
                                                authorization: .readChats) {
                XCTFail("Unexpected access to the chat store")
                return []
            }
            XCTAssertEqual(response.status, status)
        }
    }

    func testCapabilitiesDoNotClaimUnimplementedOperations() throws {
        let response = AppBridgeAPI.handle(method: "GET", path: "/app/v1/capabilities",
                                            authorization: .readChats) { [] }
        let object = try json(response)
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(object["capabilities"] as? [String], ["chats.list", "chats.read", "chats.toolCalls"])
    }

    func testNativeModelIDsAndAgentPins() {
        let local = "/models/a"
        let remote = ChatModelSelection.tag(localPath: "", lanChatModelId: "remote-model")
        XCTAssertEqual(AppBridgeLiveAPI.pinnedTag(local, choices: [local, remote]), local)
        XCTAssertEqual(AppBridgeLiveAPI.pinnedTag("remote-model", choices: [local, remote]), remote)
        XCTAssertNil(AppBridgeLiveAPI.pinnedTag("/other/model", choices: [local, remote]))
        XCTAssertNil(AppBridgeLiveAPI.pinnedTag(nil, choices: [local, remote]))
        let id = AppBridgeLiveAPI.modelID(local)
        XCTAssertEqual(id.count, 64)
        XCTAssertEqual(id, AppBridgeLiveAPI.modelID(local))
        XCTAssertNotEqual(id, AppBridgeLiveAPI.modelID(remote))
    }

    func testProcessOverviewIncludesOnlyLiveVisibleChatProcesses() {
        let chat = ChatSession(title: "Service")
        var hidden = ChatSession(title: "Hidden")
        hidden.isExternalBridge = true
        func managed(_ handle: String, _ session: UUID?, _ status: ProcessStatus) -> ManagedProcess {
            ManagedProcess(handle: handle, pid: 123, label: "python", command: "python app.py",
                           sessionId: session, startedAt: Date(), status: status,
                           kind: .host(Process()), output: ProcessOutputBuffer())
        }
        let rows = AppBridgeLiveAPI.activeProcesses([
            managed("bg1", chat.id, .running), managed("bg2", chat.id, .exited(0)),
            managed("bg3", hidden.id, .running), managed("bg4", nil, .running)
        ], sessions: [chat, hidden])
        XCTAssertEqual(rows.map(\.handle), ["bg1"])
        XCTAssertEqual(rows.first?.sessionTitle, "Service")
        XCTAssertEqual(rows.first?.command, "python app.py")
    }

    private func json(_ response: AppBridgeAPI.Response) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }
}
