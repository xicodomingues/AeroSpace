@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WindowMovedEventTest {
    init() { setUpWorkspacesForTests() }

    private func broadcasts(_ body: () async -> Void) async -> [String] {
        await checkOnFocusChangedCallbacks_nonCancellable()
        var seen: [String] = []
        broadcastObserverForTests = { event in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            seen.append(String(decoding: (try? encoder.encode(event)) ?? Data(), as: UTF8.self))
        }
        defer { broadcastObserverForTests = nil }
        await body()
        return seen
    }

    private func moves(_ body: () async -> Void) async -> [String] {
        await broadcasts(body).filter { $0.contains("\"window-moved\"") }
    }

    @Test func testCommandMoveBetweenWorkspacesSendsOneEvent() async {
        Workspace.get(byName: "a").rootTilingContainer.apply { _ = TestWindow.new(id: 1, parent: $0).focusWindow() }
        let seen = await moves {
            await parseCommand("move-node-to-workspace b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }
        #expect(seen.count == 1)
        #expect(seen.first?.contains("\"prevWorkspace\":\"a\"") == true)
        #expect(seen.first?.contains("\"workspace\":\"b\"") == true)
        #expect(seen.first?.contains("\"windowId\":1") == true)
    }

    @Test func testMoveThatCarriesFocusSendsTheFocusEventsToo() async {
        Workspace.get(byName: "a").rootTilingContainer.apply { _ = TestWindow.new(id: 1, parent: $0).focusWindow() }
        let seen = await broadcasts {
            await parseCommand("move-node-to-workspace --focus-follows-window b").cmdOrDie.run(.defaultEnv, .emptyStdin)
            await checkOnFocusChangedCallbacks_nonCancellable()
        }
        #expect(seen.count(where: { $0.contains("\"window-moved\"") }) == 1)
        #expect(seen.contains { $0.contains("\"focus-changed\"") && $0.contains("\"windowId\":1") && $0.contains("\"workspace\":\"b\"") })
        #expect(seen.contains { $0.contains("\"focused-workspace-changed\"") && $0.contains("\"workspace\":\"b\"") })
    }

    @Test func testReorderInOneWorkspaceSendsNothing() async {
        let root = Workspace.get(byName: "a").rootTilingContainer
        let w = TestWindow.new(id: 1, parent: root)
        TestWindow.new(id: 2, parent: root)
        let seen = await moves { w.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
        #expect(seen.isEmpty)
    }

    @Test func testLayoutChangeSendsNothing() async {
        Workspace.get(byName: "a").rootTilingContainer.apply {
            TestWindow.new(id: 2, parent: $0)
            _ = TestWindow.new(id: 1, parent: $0).focusWindow()
        }
        let seen = await moves {
            for command in ["layout floating", "layout tiling", "layout v_accordion", "split vertical"] {
                await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
            }
        }
        #expect(seen.isEmpty)
    }

    @Test func testNewWindowAndMinimizeSendNothing() async {
        let a = Workspace.get(byName: "a")
        let seen = await moves {
            let w = TestWindow.new(id: 1, parent: a.rootTilingContainer)
            w.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            w.bind(to: a.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        #expect(seen.isEmpty)
    }

    @Test func testWorkspaceBoundToAMonitorSendsNothing() async {
        let a = Workspace.get(byName: "a")
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let shown = globalFocus.workspace
        let seen = await moves { check(mainMonitorInfo.setVisibleWorkspace(a)) }
        check(mainMonitorInfo.setVisibleWorkspace(shown))
        #expect(seen.isEmpty)
    }

    @Test func testWindowUnderADetachedRootSendsNothing() async {
        let root = Workspace.get(byName: "a").rootTilingContainer
        let w = TestWindow.new(id: 1, parent: root)
        let seen = await moves {
            root.unbindFromParent()
            w.bind(to: Workspace.get(byName: "b").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        #expect(seen.isEmpty)
    }

    @Test func testWindowBoundAfterItsOwnUnbindSendsNothing() async {
        let w = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        let seen = await moves {
            w.unbindFromParent()
            w.bind(to: Workspace.get(byName: "b").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        #expect(seen.isEmpty)
    }
}
