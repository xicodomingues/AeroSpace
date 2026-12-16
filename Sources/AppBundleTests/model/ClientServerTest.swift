@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ClientServerTest {
    @Test func testClientRequestJsonV1_decoding() {
        let data = """
            { "command": "deprecated", "args": ["foo", "bar"], "stdin": "stdin" }
            """.data(using: .utf8)!
        let expected = ClientRequest(args: ["foo", "bar"], stdin: "stdin", windowId: nil, workspace: nil)
            .with(\.windowId, nil)
            .with(\.workspace, nil)
        assertSucc(ClientRequest.decodeJson(data), expected)
    }

    @Test func testClientRequestJsonV2_decoding() {
        let data = """
            { "args": ["foo", "bar"], "stdin": "stdin" }
            """.data(using: .utf8)!
        let expected = ClientRequest(args: ["foo", "bar"], stdin: "stdin", windowId: nil, workspace: nil)
            .with(\.windowId, nil)
            .with(\.workspace, nil)
        assertSucc(ClientRequest.decodeJson(data), expected)
    }

    @Test func testClientRequestJsonV3_decoding() {
        let data = """
            { "args": ["foo", "bar"], "stdin": "stdin", "windowId": null, "workspace": null }
            """.data(using: .utf8)!
        let expected = ClientRequest(args: ["foo", "bar"], stdin: "stdin", windowId: nil, workspace: nil)
        assertSucc(ClientRequest.decodeJson(data), expected)
    }

    @Test func testClientRequestJsonV3_decoding2() {
        let data = """
            { "args": ["foo", "bar"], "stdin": "stdin", "windowId": 1, "workspace": "foo" }
            """.data(using: .utf8)!
        let expected = ClientRequest(args: ["foo", "bar"], stdin: "stdin", windowId: 1, workspace: "foo")
        assertSucc(ClientRequest.decodeJson(data), expected)
    }

    @Test func testClientRequestJsonV9999_decoding() {
        let data = """
            { "args": ["foo", "bar"], "stdin": "stdin", "yet another future field": 1 }
            """.data(using: .utf8)!
        assertSucc(ClientRequest.decodeJson(data))
    }

    @Test func testClientRequestClient_decoding() {
        let data = """
            { "args": ["foo"], "stdin": "", "windowId": null, "workspace": null, "client": "glance" }
            """.data(using: .utf8)!
        let decoded = try? ClientRequest.decodeJson(data).get()
        assertEquals(decoded?.client, "glance")
        assertEquals(decoded?.args, ["foo"])
    }

    @Test func testClientRequestClient_encoding() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let req = ClientRequest(args: ["a"], stdin: "", windowId: nil, workspace: nil, client: "open")
        assertEquals(
            String(decoding: try encoder.encode(req), as: UTF8.self),
            #"{"args":["a"],"client":"open","stdin":"","windowId":null,"workspace":null}"#,
        )
    }

    // The request as the server decoded it before `client` existed: it names only its own keys
    @Test func testClientRequestWithClient_decodesOnAServerFromBeforeTheField() throws {
        struct PreChangeRequest: Decodable {
            let args: [String]
            let stdin: String
            let windowId: OpaqueWindowId??
            let workspace: String??
        }
        let sent = try JSONEncoder().encode(ClientRequest(args: ["foo"], stdin: "in", windowId: 1, workspace: "w", client: "zsh"))
        let decoded = try JSONDecoder().decode(PreChangeRequest.self, from: sent)
        assertEquals(decoded.args, ["foo"])
        assertEquals(decoded.stdin, "in")
        assertEquals(decoded.windowId, .some(1))
        assertEquals(decoded.workspace, .some("w"))
    }

    @Test func testClientRequestJsonCompatibility_encoding() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let testData = [
            (ClientRequest(args: ["args"], stdin: "stdin", windowId: 0, workspace: "foo"), """
                {"args":["args"],"stdin":"stdin","windowId":0,"workspace":"foo"}
                """),
            (ClientRequest(args: ["args"], stdin: "stdin", windowId: nil, workspace: nil), """
                {"args":["args"],"stdin":"stdin","windowId":null,"workspace":null}
                """),
        ]
        for (req, expectedJson) in testData {
            let data = try! encoder.encode(req)
            let str = String.init(data: data, encoding: .utf8)!
            assertEquals(str, expectedJson)
        }
    }

    @Test func testServerEventEncoding() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let testData: [(ServerEvent, String)] = [
            (.focusChanged(windowId: 123, workspace: "1"),
             #"{"_event":"focus-changed","cause":[],"windowId":123,"workspace":"1"}"#),

            (.focusedMonitorChanged(workspace: "2", monitorId_oneBased: 1),
             #"{"_event":"focused-monitor-changed","cause":[],"monitorId":1,"workspace":"2"}"#),

            (.windowClosed(windowId: 456, workspace: "2"),
             #"{"_event":"window-closed","windowId":456,"workspace":"2"}"#),

            (.workspaceChanged(workspace: "2", prevWorkspace: "1"),
             #"{"_event":"focused-workspace-changed","cause":[],"prevWorkspace":"1","workspace":"2"}"#),

            (.focusChanged(windowId: 123, workspace: "1", cause: ["key", "command:focus@glance"]),
             #"{"_event":"focus-changed","cause":["key","command:focus@glance"],"windowId":123,"workspace":"1"}"#),

            (.focusedMonitorChanged(workspace: "2", monitorId_oneBased: 1, cause: ["mouse"]),
             #"{"_event":"focused-monitor-changed","cause":["mouse"],"monitorId":1,"workspace":"2"}"#),

            (.workspaceChanged(workspace: "2", prevWorkspace: "1", cause: ["ax:AXFocusedWindowChanged"]),
             #"{"_event":"focused-workspace-changed","cause":["ax:AXFocusedWindowChanged"],"prevWorkspace":"1","workspace":"2"}"#),

            (.modeChanged(mode: "resize"),
             #"{"_event":"mode-changed","mode":"resize"}"#),

            (.windowDetected(windowId: 456, workspace: "1", appBundleId: "com.example", appName: "Example"),
             #"{"_event":"window-detected","appBundleId":"com.example","appName":"Example","windowId":456,"workspace":"1"}"#),

            (.bindingTriggered(mode: "main", binding: "alt-h"),
             #"{"_event":"binding-triggered","binding":"alt-h","mode":"main"}"#),

            (.windowMoved(windowId: 456, workspace: "2", prevWorkspace: "1"),
             #"{"_event":"window-moved","prevWorkspace":"1","windowId":456,"workspace":"2"}"#),
        ]
        for (event, expectedJson) in testData {
            let data = try! encoder.encode(event)
            let str = String(data: data, encoding: .utf8)!
            assertEquals(str, expectedJson)
        }
    }

    @Test func testServerEventDecoding() {
        let testData: [(String, ServerEventType)] = [
            (#"{"_event":"focus-changed","windowId":123,"workspace":"1","monitorId":1}"#, .focusChanged),
            (#"{"_event":"focused-monitor-changed","workspace":"2","monitorId":1}"#, .focusedMonitorChanged),
            (#"{"_event":"focused-workspace-changed","workspace":"2","prevWorkspace":"1"}"#, .workspaceChanged),
            (#"{"_event":"mode-changed","mode":"resize"}"#, .modeChanged),
            (#"{"_event":"window-detected","windowId":456}"#, .windowDetected),
            (#"{"_event":"binding-triggered","mode":"main","binding":"alt-h"}"#, .bindingTriggered),
            (#"{"_event":"window-moved","windowId":456,"workspace":"2","prevWorkspace":"1"}"#, .windowMoved),
            (#"{"_event":"window-closed","windowId":456,"workspace":"2"}"#, .windowClosed),
        ]
        for (json, expectedEventType) in testData {
            let data = json.data(using: .utf8)!
            let event = try! JSONDecoder().decode(ServerEvent.self, from: data)
            assertEquals(event.eventType, expectedEventType)
        }
    }
}
