//
//  ACPModelTests.swift
//  ACPModelTests
//
//  Tests for ACPModel types
//

import XCTest
@testable import ACPModel

final class ACPModelTests: XCTestCase {

    // MARK: - Message Tests

    func testJSONRPCRequestEncoding() throws {
        let request = JSONRPCRequest(
            id: .number(1),
            method: "test/method",
            params: AnyCodable(["key": "value"])
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(json["id"] as? Int, 1)
        XCTAssertEqual(json["method"] as? String, "test/method")
    }

    func testJSONRPCResponseDecoding() throws {
        let json = """
        {
            "jsonrpc": "2.0",
            "id": 1,
            "result": {"status": "ok"}
        }
        """

        let decoder = JSONDecoder()
        let response = try decoder.decode(JSONRPCResponse.self, from: json.data(using: .utf8)!)

        XCTAssertEqual(response.id, .number(1))
        XCTAssertNotNil(response.result)
        XCTAssertNil(response.error)
    }

    func testMessageDecoding() throws {
        let requestJson = """
        {"jsonrpc": "2.0", "id": 1, "method": "test", "params": {}}
        """
        let notificationJson = """
        {"jsonrpc": "2.0", "method": "notify", "params": {}}
        """
        let responseJson = """
        {"jsonrpc": "2.0", "id": 1, "result": null}
        """

        let decoder = JSONDecoder()

        let request = try decoder.decode(Message.self, from: requestJson.data(using: .utf8)!)
        if case .request(let r) = request {
            XCTAssertEqual(r.method, "test")
        } else {
            XCTFail("Expected request")
        }

        let notification = try decoder.decode(Message.self, from: notificationJson.data(using: .utf8)!)
        if case .notification(let n) = notification {
            XCTAssertEqual(n.method, "notify")
        } else {
            XCTFail("Expected notification")
        }

        let response = try decoder.decode(Message.self, from: responseJson.data(using: .utf8)!)
        if case .response(let r) = response {
            XCTAssertEqual(r.id, .number(1))
        } else {
            XCTFail("Expected response")
        }
    }

    func testMessageWithNullIdDecodesAsNotification() throws {
        let notificationWithNullId = """
        {"jsonrpc":"2.0","id":null,"method":"session/update","params":{"sessionId":"s1"}}
        """

        let message = try JSONDecoder().decode(Message.self, from: notificationWithNullId.data(using: .utf8)!)
        if case .notification(let notification) = message {
            XCTAssertEqual(notification.method, "session/update")
        } else {
            XCTFail("Expected notification for null id")
        }
    }

    func testMessageWithInvalidIdTypeDecodesAsNotification() throws {
        let notificationWithInvalidId = """
        {"jsonrpc":"2.0","id":{"bad":true},"method":"session/update","params":{"sessionId":"s1"}}
        """

        let message = try JSONDecoder().decode(Message.self, from: notificationWithInvalidId.data(using: .utf8)!)
        if case .notification(let notification) = message {
            XCTAssertEqual(notification.method, "session/update")
        } else {
            XCTFail("Expected notification for invalid id type")
        }
    }

    // MARK: - Session Tests

    func testSessionIdEncoding() throws {
        let sessionId = SessionId("test-session-123")
        let encoder = JSONEncoder()
        let data = try encoder.encode(sessionId)
        let string = String(data: data, encoding: .utf8)

        XCTAssertEqual(string, "\"test-session-123\"")
    }

    func testClientInfoEncoding() throws {
        let info = ClientInfo(name: "TestClient", title: "Test", version: "1.0.0")
        let encoder = JSONEncoder()
        let data = try encoder.encode(info)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["name"] as? String, "TestClient")
        XCTAssertEqual(json["title"] as? String, "Test")
        XCTAssertEqual(json["version"] as? String, "1.0.0")
    }

    func testInitializeProtocolVersionDecodingIsLenient() throws {
        let requestJson = """
        {
            "protocolVersion": "2025-03-26",
            "clientCapabilities": {
                "fs": {"readTextFile": true, "writeTextFile": true},
                "terminal": true
            }
        }
        """
        let responseJson = """
        {
            "protocolVersion": "1",
            "agentCapabilities": {}
        }
        """

        let decoder = JSONDecoder()
        let request = try decoder.decode(InitializeRequest.self, from: requestJson.data(using: .utf8)!)
        let response = try decoder.decode(InitializeResponse.self, from: responseJson.data(using: .utf8)!)

        XCTAssertEqual(request.protocolVersion, 1)
        XCTAssertEqual(response.protocolVersion, 1)
    }

    func testSessionInfoAdditionalDirectoriesDecoding() throws {
        let json = """
        {
            "sessionId": "session-123",
            "cwd": "/tmp/project",
            "additionalDirectories": ["/tmp/shared"],
            "title": "Review ACP"
        }
        """

        let info = try JSONDecoder().decode(SessionInfo.self, from: json.data(using: .utf8)!)

        XCTAssertEqual(info.sessionId.value, "session-123")
        XCTAssertEqual(info.cwd, "/tmp/project")
        XCTAssertEqual(info.additionalDirectories, ["/tmp/shared"])
        XCTAssertEqual(info.title, "Review ACP")
    }

    func testCloseSessionRequestEncoding() throws {
        let request = CloseSessionRequest(sessionId: SessionId("session-123"))
        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["sessionId"] as? String, "session-123")
    }

    func testNewSessionRequestEncodingIncludesAdditionalDirectories() throws {
        let request = NewSessionRequest(
            cwd: "/tmp/project",
            additionalDirectories: ["/tmp/shared"],
            mcpServers: []
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["cwd"] as? String, "/tmp/project")
        XCTAssertEqual(json["additionalDirectories"] as? [String], ["/tmp/shared"])
        XCTAssertEqual((json["mcpServers"] as? [Any])?.count, 0)
    }

    func testCloseSessionResponseEncoding() throws {
        let response = CloseSessionResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertTrue(json.isEmpty)
    }

    func testLoadSessionRequestEncoding() throws {
        let request = LoadSessionRequest(
            sessionId: SessionId("session-123"),
            cwd: "/tmp/project",
            additionalDirectories: ["/tmp/shared"],
            mcpServers: []
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["sessionId"] as? String, "session-123")
        XCTAssertEqual(json["cwd"] as? String, "/tmp/project")
        XCTAssertEqual(json["additionalDirectories"] as? [String], ["/tmp/shared"])
        XCTAssertEqual((json["mcpServers"] as? [Any])?.count, 0)
    }

    func testResumeSessionRequestDecodingDefaultsMissingMCPServers() throws {
        let json = """
        {
            "sessionId": "session-123",
            "cwd": "/tmp/project",
            "additionalDirectories": ["/tmp/shared"]
        }
        """

        let request = try JSONDecoder().decode(ResumeSessionRequest.self, from: json.data(using: .utf8)!)

        XCTAssertEqual(request.sessionId.value, "session-123")
        XCTAssertEqual(request.cwd, "/tmp/project")
        XCTAssertEqual(request.additionalDirectories, ["/tmp/shared"])
        XCTAssertTrue(request.mcpServers.isEmpty)
    }

    func testResumeSessionResponseEncodingOmitsEmptyStateByDefault() throws {
        let response = ResumeSessionResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertTrue(json.isEmpty)
    }

    func testDeleteSessionRequestAndResponseEncoding() throws {
        let request = DeleteSessionRequest(sessionId: SessionId("session-123"))
        let response = DeleteSessionResponse()
        let encoder = JSONEncoder()

        let requestJson = try JSONSerialization.jsonObject(with: encoder.encode(request)) as! [String: Any]
        let responseJson = try JSONSerialization.jsonObject(with: encoder.encode(response)) as! [String: Any]

        XCTAssertEqual(requestJson["sessionId"] as? String, "session-123")
        XCTAssertTrue(responseJson.isEmpty)
    }

    func testLogoutRequestAndResponseEncoding() throws {
        let encoder = JSONEncoder()
        let requestJson = try JSONSerialization.jsonObject(with: encoder.encode(LogoutRequest())) as! [String: Any]
        let responseJson = try JSONSerialization.jsonObject(with: encoder.encode(LogoutResponse())) as! [String: Any]

        XCTAssertTrue(requestJson.isEmpty)
        XCTAssertTrue(responseJson.isEmpty)
    }

    func testAgentCapabilitiesDecodeStableAuthAndSessionFeatures() throws {
        let json = """
        {
            "auth": {"logout": {}},
            "sessionCapabilities": {
                "additionalDirectories": {},
                "delete": {},
                "resume": {}
            }
        }
        """

        let capabilities = try JSONDecoder().decode(AgentCapabilities.self, from: json.data(using: .utf8)!)

        XCTAssertNotNil(capabilities.auth?.logout)
        XCTAssertNotNil(capabilities.sessionCapabilities?.additionalDirectories)
        XCTAssertNotNil(capabilities.sessionCapabilities?.delete)
        XCTAssertNotNil(capabilities.sessionCapabilities?.resume)
    }

    func testLoadSessionResponseEncodingOmitsSessionIdByDefault() throws {
        let response = LoadSessionResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["sessionId"])
    }

    func testKillTerminalResponseEncodingOmitsSuccessByDefault() throws {
        let response = KillTerminalResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["success"])
    }

    func testReleaseTerminalResponseEncodingOmitsSuccessByDefault() throws {
        let response = ReleaseTerminalResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["success"])
    }

    func testSetModeResponseEncodingOmitsSuccessByDefault() throws {
        let response = SetModeResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["success"])
    }

    func testSetModelResponseEncodingOmitsSuccessByDefault() throws {
        let response = SetModelResponse()
        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertNil(json["success"])
    }

    func testRequestPermissionRequestEncodingUsesToolCallUpdateShape() throws {
        let request = RequestPermissionRequest(
            options: [PermissionOption(kind: "allow_once", name: "Allow once", optionId: "allow-once")],
            sessionId: SessionId("session-123"),
            toolCall: ToolCallUpdate(
                toolCallId: "tool-123",
                status: .pending,
                title: "Read /tmp/file.txt"
            )
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let toolCall = try XCTUnwrap(json["toolCall"] as? [String: Any])

        XCTAssertNil(json["message"])
        XCTAssertEqual(json["sessionId"] as? String, "session-123")
        XCTAssertEqual((json["options"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(toolCall["toolCallId"] as? String, "tool-123")
        XCTAssertEqual(toolCall["status"] as? String, "pending")
        XCTAssertEqual(toolCall["title"] as? String, "Read /tmp/file.txt")
    }

    func testRequestPermissionRequestDecodingAllowsMinimalToolCallUpdateShape() throws {
        let json = """
        {
            "sessionId": "session-123",
            "options": [
                {"kind": "allow_once", "name": "Allow once", "optionId": "allow-once"}
            ],
            "toolCall": {
                "toolCallId": "tool-123",
                "rawInput": {"path": "/tmp/file.txt"}
            }
        }
        """

        let decoder = JSONDecoder()
        let request = try decoder.decode(RequestPermissionRequest.self, from: json.data(using: .utf8)!)

        XCTAssertEqual(request.sessionId.value, "session-123")
        XCTAssertEqual(request.toolCall.toolCallId, "tool-123")
        XCTAssertNil(request.toolCall.status)
        let rawInput = try XCTUnwrap(request.toolCall.rawInput?.value as? [String: Any])
        XCTAssertEqual(rawInput["path"] as? String, "/tmp/file.txt")
    }

    // MARK: - Content Tests

    func testTextContentEncoding() throws {
        let content = TextContent(text: "Hello, world!")
        let encoder = JSONEncoder()
        let data = try encoder.encode(content)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["type"] as? String, "text")
        XCTAssertEqual(json["text"] as? String, "Hello, world!")
    }

    func testContentBlockDecoding() throws {
        let textJson = """
        {"type": "text", "text": "Hello"}
        """

        let decoder = JSONDecoder()
        let block = try decoder.decode(ContentBlock.self, from: textJson.data(using: .utf8)!)

        if case .text(let content) = block {
            XCTAssertEqual(content.text, "Hello")
        } else {
            XCTFail("Expected text content")
        }
    }

    // MARK: - Embedded Resource Tests

    /// `json` decoded as a `T` through each coder a frame can arrive through: the package's own,
    /// which carries the wire, and Foundation's.
    private func decoded<T: Decodable>(
        _ type: T.Type, _ json: String
    ) throws -> [(coder: String, value: T)] {
        let data = Data(json.utf8)
        return [
            ("ACP", try ACPJSONDecoder().decode(type, from: data)),
            ("Foundation", try JSONDecoder().decode(type, from: data)),
        ]
    }

    /// The coders that decode `json` as a `T` without an error.
    private func accepting<T: Decodable>(_ type: T.Type, _ json: String) -> [String] {
        let data = Data(json.utf8)
        var coders: [String] = []
        if (try? ACPJSONDecoder().decode(type, from: data)) != nil { coders.append("ACP") }
        if (try? JSONDecoder().decode(type, from: data)) != nil { coders.append("Foundation") }
        return coders
    }

    /// A content block that embeds `resource`, as an agent writes it.
    private func resourceFrame(_ resource: String) -> String {
        #"{"type":"resource","resource":\#(resource)}"#
    }

    /// Resource contents decode by their `type` where they have one, and by their payload key
    /// where they have none, `text` before `blob`; a null counts as absent. A row is the object
    /// and what it decodes to: kind, payload, `uri` and `mimeType`, a nil one as `-`.
    func testEmbeddedResourceDecodesWithOrWithoutATag() throws {
        let accepted: [(resource: String, expected: String)] = [
            (#"{"uri":"u","mimeType":"video/mp4","blob":"AAEC"}"#, "blob AAEC u video/mp4"),
            (#"{"uri":"u","mimeType":"text/plain","text":"hi"}"#, "text hi u text/plain"),
            (#"{"uri":"u","text":"hi","blob":"AAEC"}"#, "text hi u -"),
            (#"{"type":"blob","uri":"u","blob":"AAEC"}"#, "blob AAEC u -"),
            (#"{"type":"text","uri":"u","text":"hi"}"#, "text hi u -"),
            (#"{"uri":"u","text":null,"blob":"AAEC"}"#, "blob AAEC u -"),
            (#"{"type":null,"uri":"u","text":"hi","blob":null}"#, "text hi u -"),
        ]
        for (resource, expected) in accepted {
            for (coder, block) in try decoded(ContentBlock.self, resourceFrame(resource)) {
                guard case .resource(let content) = block else {
                    XCTFail("\(coder): \(resource): not a resource block")
                    continue
                }
                let embedded = content.resource
                let kind: String
                switch embedded {
                case .text(let contents): kind = "text \(contents.text)"
                case .blob(let contents): kind = "blob \(contents.blob)"
                }
                let found = "\(kind) \(embedded.uri ?? "-") \(embedded.mimeType ?? "-")"
                XCTAssertEqual(found, expected, "\(coder): \(resource)")
            }
        }
    }

    /// The tag this package writes stays on the wire: each kind is written with its `type`, and
    /// its payload under the key of the same name.
    func testEmbeddedResourceIsWrittenWithItsTag() throws {
        let written: [(resource: EmbeddedResourceType, type: String, payload: String)] = [
            (.text(EmbeddedTextResourceContents(text: "hi", uri: "u")), "text", "hi"),
            (.blob(EmbeddedBlobResourceContents(blob: "AAEC", uri: "u")), "blob", "AAEC"),
        ]
        for (resource, type, payload) in written {
            let block = ContentBlock.resource(ResourceContent(resource: resource))
            let json = try JSONSerialization.jsonObject(with: ACPJSONEncoder().encode(block))
            let nested = try XCTUnwrap((json as? [String: Any])?["resource"] as? [String: Any])
            XCTAssertEqual(nested["type"] as? String, type)
            XCTAssertEqual(nested[type] as? String, payload)
            XCTAssertEqual(nested["uri"] as? String, "u")
        }
    }

    /// A `type` that is present decides, whatever else the object holds, so an unknown one, one
    /// without its payload key, and one over the other kind's payload are refused; with none, a
    /// payload key and a `uri` are both required.
    func testEmbeddedResourceRefusesAnUnknownTagAndMissingKeys() {
        let refused: [(why: String, resource: String)] = [
            ("an unknown tag over a blob", #"{"type":"video","uri":"u","blob":"AAEC"}"#),
            ("a blob tag with no blob", #"{"type":"blob","uri":"u"}"#),
            ("a text tag with no text", #"{"type":"text","uri":"u"}"#),
            ("a text tag over a blob", #"{"type":"text","uri":"u","blob":"AAEC"}"#),
            ("a blob tag over a text", #"{"type":"blob","uri":"u","text":"hi"}"#),
            ("no tag and no payload", #"{"uri":"u","mimeType":"video/mp4"}"#),
            ("no tag and a null payload", #"{"uri":"u","text":null,"blob":null}"#),
            ("no tag and a text with no uri", #"{"text":"hi"}"#),
            ("no tag and a blob with no uri", #"{"blob":"AAEC"}"#),
        ]
        for (why, resource) in refused {
            XCTAssertEqual(accepting(ContentBlock.self, resourceFrame(resource)), [], why)
        }
    }

    // MARK: - Tool Call Supplied Content Tests

    /// The `uri` of the resource a tool call's content block embeds, nil for any other content.
    private func embeddedURI(_ content: ToolCallContent?) -> String? {
        if case .content(.resource(let block))? = content { return block.resource.uri }
        return nil
    }

    /// Whether the written form of `value` has a `content` key.
    private func writesContent<T: Encodable>(_ value: T) throws -> Bool {
        let json = try JSONSerialization.jsonObject(with: ACPJSONEncoder().encode(value))
        return (json as? [String: Any])?["content"] != nil
    }

    /// A full `tool_call` keeps a `content` it leaves out, or sends null, apart from one it sends
    /// empty: `suppliedContent` is nil for the first, `[]` for the second, and `content` is `[]`
    /// for both. An untagged video in the content decodes, in a `tool_call_update` too, and a
    /// decoded call is written with a `content` exactly when it supplies one.
    func testToolCallSuppliedContentKeepsOmittedEmptyAndPopulatedApart() throws {
        let video =
            #"{"type":"content","content":{"type":"resource","resource":"#
            + #"{"uri":"file:///a.mp4","mimeType":"video/mp4","blob":"AAEC"}}}"#
        let frames: [(why: String, content: String, supplied: Int?, uri: String?)] = [
            ("no content", "", nil, nil),
            ("a null content", #","content":null"#, nil, nil),
            ("an empty content", #","content":[]"#, 0, nil),
            ("an untagged video", #","content":[\#(video)]"#, 1, "file:///a.mp4"),
        ]
        for (why, content, supplied, uri) in frames {
            let frame = #"{"sessionUpdate":"tool_call","toolCallId":"t"\#(content)}"#
            for (coder, update) in try decoded(SessionUpdate.self, frame) {
                guard case .toolCall(let call) = update else {
                    XCTFail("\(coder): \(why): not a tool call")
                    continue
                }
                XCTAssertEqual(call.suppliedContent?.count, supplied, "\(coder): \(why)")
                XCTAssertEqual(call.content.count, supplied ?? 0, "\(coder): \(why)")
                XCTAssertEqual(embeddedURI(call.suppliedContent?.first), uri, "\(coder): \(why)")
                XCTAssertEqual(try writesContent(update), supplied != nil, "\(coder): \(why)")
            }
        }
        let partial =
            #"{"sessionUpdate":"tool_call_update","toolCallId":"t","content":[\#(video)]}"#
        for (coder, update) in try decoded(SessionUpdate.self, partial) {
            guard case .toolCallUpdate(let details) = update else {
                XCTFail("\(coder): not a tool call update")
                continue
            }
            XCTAssertEqual(embeddedURI(details.content?.first), "file:///a.mp4", coder)
        }
    }

    /// Construction says which of the three a call is: the `content:` argument supplies, `[]` as
    /// its default too, and `suppliedContent: nil` supplies nothing. A copy that passes
    /// `suppliedContent` on keeps the case, and `content` is written exactly when supplied: the
    /// default call is written with `"content":[]`.
    func testToolCallConstructionAndCopyKeepSuppliedContent() throws {
        let text = ToolCallContent.content(.text(TextContent(text: "hi")))
        let calls: [(why: String, call: ToolCallUpdate, supplied: Int?)] = [
            ("the default content", ToolCallUpdate(toolCallId: "t"), 0),
            ("a content array", ToolCallUpdate(toolCallId: "t", content: [text]), 1),
            ("nothing supplied", ToolCallUpdate(toolCallId: "t", suppliedContent: nil), nil),
            ("an empty array supplied", ToolCallUpdate(toolCallId: "t", suppliedContent: []), 0),
        ]
        for (why, call, supplied) in calls {
            let copy = ToolCallUpdate(
                toolCallId: call.toolCallId, status: call.status, title: call.title,
                kind: call.kind, suppliedContent: call.suppliedContent, locations: call.locations,
                rawInput: call.rawInput, rawOutput: call.rawOutput, _meta: call._meta)
            for value in [call, copy] {
                XCTAssertEqual(value.suppliedContent?.count, supplied, why)
                XCTAssertEqual(value.content.count, supplied ?? 0, why)
                XCTAssertEqual(try writesContent(value), supplied != nil, why)
            }
        }
        let written = try ACPJSONEncoder().encode(
            ToolCallUpdate(toolCallId: "t", status: .completed, title: "T", kind: .read))
        XCTAssertEqual(
            String(decoding: written, as: UTF8.self),
            #"{"toolCallId":"t","title":"T","kind":"read","status":"completed","content":[]}"#)
    }

    // MARK: - Tool Tests

    func testToolKindRawValues() {
        XCTAssertEqual(ToolKind.read.rawValue, "read")
        XCTAssertEqual(ToolKind.edit.rawValue, "edit")
        XCTAssertEqual(ToolKind.execute.rawValue, "execute")
        XCTAssertEqual(ToolKind.switchMode.rawValue, "switch_mode")
    }

    func testToolStatusRawValues() {
        XCTAssertEqual(ToolStatus.pending.rawValue, "pending")
        XCTAssertEqual(ToolStatus.inProgress.rawValue, "in_progress")
        XCTAssertEqual(ToolStatus.completed.rawValue, "completed")
        XCTAssertEqual(ToolStatus.failed.rawValue, "failed")
    }

    // MARK: - Capabilities Tests

    func testClientCapabilitiesEncoding() throws {
        let capabilities = ClientCapabilities(
            fs: FileSystemCapabilities(readTextFile: true, writeTextFile: true),
            terminal: true,
            meta: nil
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(capabilities)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["terminal"] as? Bool, true)
        let fs = json["fs"] as! [String: Any]
        XCTAssertEqual(fs["readTextFile"] as? Bool, true)
        XCTAssertEqual(fs["writeTextFile"] as? Bool, true)
    }

    func testDraftCapabilitiesEncoding() throws {
        let capabilities = ClientCapabilities(
            fs: FileSystemCapabilities(readTextFile: true, writeTextFile: false),
            terminal: false,
            session: ClientSessionCapabilities(
                configOptions: SessionConfigOptionsCapabilities(boolean: BooleanConfigOptionCapabilities())
            ),
            plan: PlanCapabilities(),
            auth: AuthCapabilities(terminal: true),
            elicitation: ElicitationCapabilities(form: ElicitationFormCapabilities(), url: ElicitationUrlCapabilities()),
            nes: ClientNesCapabilities(jump: NesJumpCapabilities(), rename: NesRenameCapabilities()),
            positionEncodings: [.utf8, .utf16]
        )

        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(capabilities)) as! [String: Any]

        XCTAssertNotNil(json["session"])
        XCTAssertNotNil(json["plan"])
        XCTAssertEqual((json["auth"] as? [String: Any])?["terminal"] as? Bool, true)
        XCTAssertNotNil(json["elicitation"])
        XCTAssertNotNil(json["nes"])
        XCTAssertEqual(json["positionEncodings"] as? [String], ["utf-8", "utf-16"])
    }

    func testAgentCapabilitiesDecodeDraftFeatures() throws {
        let json = """
        {
            "mcpCapabilities": {"http": true, "acp": true},
            "providers": {},
            "nes": {
                "events": {
                    "document": {
                        "didOpen": {},
                        "didChange": {"syncKind": "incremental"}
                    }
                },
                "context": {
                    "recentFiles": {"maxCount": 5}
                }
            },
            "positionEncoding": "utf-8"
        }
        """

        let capabilities = try JSONDecoder().decode(AgentCapabilities.self, from: json.data(using: .utf8)!)

        XCTAssertEqual(capabilities.mcpCapabilities?.acp, true)
        XCTAssertNotNil(capabilities.providers)
        XCTAssertNotNil(capabilities.nes?.events?.document?.didOpen)
        XCTAssertEqual(capabilities.nes?.events?.document?.didChange?.syncKind, .incremental)
        XCTAssertEqual(capabilities.nes?.context?.recentFiles?.maxCount, 5)
        XCTAssertEqual(capabilities.positionEncoding?.value, "utf-8")
    }

    func testDraftMCPServerAcpEncodingAndLegacyDecode() throws {
        let config = MCPServerConfig.acp(MCPAcpServerConfig(name: "Client MCP", serverId: "server-1"))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]

        XCTAssertEqual(json["type"] as? String, "acp")
        XCTAssertEqual(json["name"] as? String, "Client MCP")
        XCTAssertEqual(json["serverId"] as? String, "server-1")

        let legacy = """
        {"type":"acp","name":"Client MCP","id":"legacy-server"}
        """
        let decoded = try JSONDecoder().decode(MCPServerConfig.self, from: legacy.data(using: .utf8)!)

        if case .acp(let acp) = decoded {
            XCTAssertEqual(acp.serverId.value, "legacy-server")
        } else {
            XCTFail("Expected ACP MCP server config")
        }
    }

    func testPlanUpdateAndRemovedSessionUpdates() throws {
        let itemsJson = """
        {
            "sessionUpdate": "plan_update",
            "plan": {
                "type": "items",
                "id": "p1",
                "entries": [
                    {"content": "Ship draft support", "priority": "high", "status": "in_progress"}
                ]
            }
        }
        """
        let removedJson = """
        {
            "sessionUpdate": "plan_removed",
            "id": "p1"
        }
        """

        let decoder = JSONDecoder()
        let update = try decoder.decode(SessionUpdate.self, from: itemsJson.data(using: .utf8)!)
        let removed = try decoder.decode(SessionUpdate.self, from: removedJson.data(using: .utf8)!)

        XCTAssertEqual(update.sessionUpdateType, "plan_update")
        if case .items(let items) = update.planUpdate?.plan {
            XCTAssertEqual(items.planId, "p1")
            XCTAssertEqual(items.entries.first?.content, "Ship draft support")
        } else {
            XCTFail("Expected item plan update")
        }

        XCTAssertEqual(removed.planRemoved?.planId, "p1")

        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as! [String: Any]
        let encodedPlan = encoded["plan"] as? [String: Any]
        XCTAssertEqual(encoded["sessionUpdate"] as? String, "plan_update")
        XCTAssertEqual(encodedPlan?["planId"] as? String, "p1")
    }

    func testDraftProvidersElicitationNesAndDocumentModels() throws {
        let provider = ProviderInfo(
            providerId: "anthropic",
            supported: [.anthropic, .openai],
            required: true,
            current: ProviderCurrentConfig(apiType: .anthropic, baseUrl: "https://api.anthropic.com")
        )
        let elicitation = CreateElicitationRequest(
            mode: "form",
            message: "Choose model",
            sessionId: SessionId("session-1"),
            requestedSchema: ElicitationSchema(
                properties: ["model": AnyCodable(["type": "string"])]
            )
        )
        let suggestion = NesSuggestion(
            kind: "edit",
            id: "sug-1",
            uri: "file:///tmp/main.swift",
            edits: [
                NesTextEdit(
                    range: ACPModel.TextRange(
                        start: TextPosition(line: 1, character: 0),
                        end: TextPosition(line: 1, character: 3)
                    ),
                    newText: "let"
                )
            ]
        )
        let suggestRequest = SuggestNesRequest(
            sessionId: SessionId("session-1"),
            uri: "file:///tmp/main.swift",
            version: 3,
            position: TextPosition(line: 1, character: 4),
            triggerKind: .manual,
            context: NesSuggestContext(
                recentFiles: [
                    NesRecentFile(uri: "file:///tmp/other.swift", languageId: "swift", text: "let other = 1"),
                ],
                diagnostics: [
                    NesDiagnostic(
                        uri: "file:///tmp/main.swift",
                        range: ACPModel.TextRange(
                            start: TextPosition(line: 1, character: 0),
                            end: TextPosition(line: 1, character: 3)
                        ),
                        severity: .warning,
                        message: "Replace var with let"
                    ),
                ]
            )
        )
        let document = DidFocusDocumentNotification(
            sessionId: SessionId("session-1"),
            uri: "file:///tmp/main.swift",
            version: 2,
            position: TextPosition(line: 1, character: 4),
            visibleRange: ACPModel.TextRange(
                start: TextPosition(line: 0, character: 0),
                end: TextPosition(line: 20, character: 0)
            )
        )

        let encoder = JSONEncoder()
        let providerJson = try JSONSerialization.jsonObject(with: encoder.encode(ListProvidersResponse(providers: [provider]))) as! [String: Any]
        let elicitationJson = try JSONSerialization.jsonObject(with: encoder.encode(elicitation)) as! [String: Any]
        let suggestionJson = try JSONSerialization.jsonObject(with: encoder.encode(SuggestNesResponse(suggestions: [suggestion]))) as! [String: Any]
        let suggestRequestJson = try JSONSerialization.jsonObject(with: encoder.encode(suggestRequest)) as! [String: Any]
        let documentJson = try JSONSerialization.jsonObject(with: encoder.encode(document)) as! [String: Any]

        XCTAssertEqual(((providerJson["providers"] as? [[String: Any]])?.first)?["providerId"] as? String, "anthropic")
        XCTAssertEqual(elicitationJson["mode"] as? String, "form")
        XCTAssertEqual(((suggestionJson["suggestions"] as? [[String: Any]])?.first)?["kind"] as? String, "edit")
        XCTAssertEqual(((suggestRequestJson["context"] as? [String: Any])?["diagnostics"] as? [[String: Any]])?.first?["severity"] as? String, "warning")
        XCTAssertEqual(documentJson["visibleRange"] as? [String: Any] != nil, true)
    }

    // MARK: - AnyCodable Tests

    func testAnyCodableWithPrimitives() throws {
        let encoder = JSONEncoder()

        let intValue = AnyCodable(42)
        let intData = try encoder.encode(intValue)
        XCTAssertEqual(String(data: intData, encoding: .utf8), "42")

        let stringValue = AnyCodable("hello")
        let stringData = try encoder.encode(stringValue)
        XCTAssertEqual(String(data: stringData, encoding: .utf8), "\"hello\"")

        let boolValue = AnyCodable(true)
        let boolData = try encoder.encode(boolValue)
        XCTAssertEqual(String(data: boolData, encoding: .utf8), "true")
    }

    func testAnyCodableWithDict() throws {
        let encoder = JSONEncoder()
        let value = AnyCodable(["key": "value", "number": 123] as [String: any Sendable])
        let data = try encoder.encode(value)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["key"] as? String, "value")
        XCTAssertEqual(json["number"] as? Int, 123)
    }

    /// Through the ACP coders, YYJSON's, whose `Double` reads a numeric string
    /// as a number: a value id such as "200000" comes back out as the string it
    /// went in as, and a number, a real, a bool, and a null each as themselves.
    func testAnyCodableKeepsANumericStringAStringThroughTheACPCoders() throws {
        let data = Data(#"{"text":"200000","int":200000,"real":1.5,"flag":true,"none":null}"#.utf8)
        let decoded = try ACPJSONDecoder().decode([String: AnyCodable].self, from: data)
        XCTAssertEqual(decoded["text"]?.value as? String, "200000")
        XCTAssertEqual(decoded["int"]?.value as? Int, 200000)
        XCTAssertEqual(decoded["real"]?.value as? Double, 1.5)
        XCTAssertEqual(decoded["flag"]?.value as? Bool, true)
        XCTAssertTrue(decoded["none"]?.value is NSNull)

        let encoded = try ACPJSONEncoder().encode(decoded)
        let json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        XCTAssertEqual(json["text"] as? String, "200000")
        XCTAssertEqual(json["int"] as? Int, 200000)
        XCTAssertEqual(json["real"] as? Double, 1.5)
        XCTAssertEqual(json["flag"] as? Bool, true)
        XCTAssertTrue(json["none"] is NSNull)
    }

    /// A JSON real keeps its fraction through `AnyCodable`, through the ACP
    /// coders and Foundation's alike: it decodes as a `Double` and goes back
    /// out as the same real. An integer stays an exact `Int`, at `Int`'s ends
    /// and past 2^53 too, and so does a real with no fraction, `1.0`, which
    /// both coders' `Int` arms read as 1; a whole number past `Int.max` is the
    /// nearest `Double`, and a numeric string, a bool, a null, an array, and
    /// an object each decode as themselves.
    func testAnyCodableKeepsARealsFractionAndAnIntegerExactThroughBothCoders() throws {
        let data = Data(
            (#"{"real":1.5,"negative":-2.25,"small":0.1,"tiny":1e-300,"whole":1.0,"#
                + #""max":9223372036854775807,"min":-9223372036854775808,"#
                + #""past53":9007199254740993,"pastMax":9223372036854775808,"#
                + #""text":"1.5","list":[1,2.5,"3",true,null],"nested":{"ratio":0.75}}"#)
                .utf8)
        typealias Coder = (
            name: String, decode: (Data) throws -> [String: AnyCodable],
            encode: ([String: AnyCodable]) throws -> Data
        )
        let coders: [Coder] = [
            (
                "ACP", { try ACPJSONDecoder().decode([String: AnyCodable].self, from: $0) },
                { try ACPJSONEncoder().encode($0) }
            ),
            (
                "Foundation", { try JSONDecoder().decode([String: AnyCodable].self, from: $0) },
                { try JSONEncoder().encode($0) }
            ),
        ]
        for coder in coders {
            let decoded = try coder.decode(data)
            let reencoded = try coder.decode(try coder.encode(decoded))
            for (pass, values) in [("decoded", decoded), ("re-encoded", reencoded)] {
                let context = "\(coder.name), \(pass)"
                assertHolds(values["real"]?.value, 1.5, context)
                assertHolds(values["negative"]?.value, -2.25, context)
                assertHolds(values["small"]?.value, 0.1, context)
                assertHolds(values["tiny"]?.value, 1e-300, context)
                assertHolds(values["whole"]?.value, 1, context)
                assertHolds(values["max"]?.value, Int.max, context)
                assertHolds(values["min"]?.value, Int.min, context)
                assertHolds(values["past53"]?.value, 9_007_199_254_740_993, context)
                assertHolds(values["pastMax"]?.value, 9_223_372_036_854_775_808.0, context)
                assertHolds(values["text"]?.value, "1.5", context)
                let list = try XCTUnwrap(values["list"]?.value as? [Any], context)
                XCTAssertEqual(list.count, 5, context)
                if list.count == 5 {
                    assertHolds(list[0], 1, context)
                    assertHolds(list[1], 2.5, context)
                    assertHolds(list[2], "3", context)
                    assertHolds(list[3], true, context)
                    XCTAssertTrue(list[4] is NSNull, context)
                }
                let nested = try XCTUnwrap(values["nested"]?.value as? [String: Any], context)
                assertHolds(nested["ratio"], 0.75, context)
            }
        }
    }

    /// `value` holds `expected` as `T` itself, not as a number of another type.
    private func assertHolds<T: Equatable>(
        _ value: Any?, _ expected: T, _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let value else {
            return XCTFail("\(context): nothing, not \(T.self) \(expected)", file: file, line: line)
        }
        XCTAssertTrue(
            type(of: value) == T.self,
            "\(context): \(type(of: value)) \(value), not \(T.self) \(expected)",
            file: file, line: line)
        XCTAssertEqual(value as? T, expected, context, file: file, line: line)
    }

    // MARK: - Request/Response Tests

    func testInitializeRequestEncoding() throws {
        let request = InitializeRequest(
            protocolVersion: 1,
            clientCapabilities: ClientCapabilities(
                fs: FileSystemCapabilities(readTextFile: true, writeTextFile: true),
                terminal: true
            ),
            clientInfo: ClientInfo(name: "Test", title: nil, version: "1.0")
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["protocolVersion"] as? Int, 1)
        XCTAssertNotNil(json["clientCapabilities"])
        XCTAssertNotNil(json["clientInfo"])
    }

    func testSessionPromptRequestEncoding() throws {
        let request = SessionPromptRequest(
            sessionId: SessionId("session-1"),
            prompt: [.text(TextContent(text: "Hello"))]
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        XCTAssertEqual(json["sessionId"] as? String, "session-1")
        XCTAssertNotNil(json["prompt"])
    }
}
