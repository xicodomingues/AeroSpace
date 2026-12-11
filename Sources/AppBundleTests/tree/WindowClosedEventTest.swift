@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WindowClosedEventTest {
    init() { setUpWorkspacesForTests() }

    private func broadcasts(_ body: () -> Void) -> [String] {
        var seen: [String] = []
        broadcastObserverForTests = { event in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            seen.append(String(decoding: (try? encoder.encode(event)) ?? Data(), as: UTF8.self))
        }
        defer { broadcastObserverForTests = nil }
        body()
        return seen
    }

    @Test func testClosedWindowOnAWorkspaceSendsOneEvent() {
        let w = TestWindow.new(id: 7, parent: Workspace.get(byName: "a").rootTilingContainer)
        let seen = broadcasts {
            let parent = w.unbindFromParent().parent
            broadcastWindowClosed(windowId: w.windowId, workspace: parent.nodeWorkspace)
        }
        #expect(seen == [#"{"_event":"window-closed","windowId":7,"workspace":"a"}"#])
    }

    @Test func testWindowWithoutAWorkspaceSendsNothing() {
        let seen = broadcasts { broadcastWindowClosed(windowId: 7, workspace: nil) }
        #expect(seen.isEmpty)
    }
}
