@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct PersistedLayoutTest {
    init() { setUpWorkspacesForTests() }

    /// The saved file is the frozen types through Codable: what a frozen world holds must come back unchanged,
    /// the order of recently used children and the most recent window included.
    @Test func testFrozenWorldSurvivesTheFile() throws {
        let workspace = Workspace.get(byName: "a")
        let root = workspace.rootTilingContainer
        TestWindow.new(id: OpaqueWindowId(1), parent: root, adaptiveWeight: 3)
        let second = TestWindow.new(id: OpaqueWindowId(2), parent: root, adaptiveWeight: 5)
        let nested = TilingContainer(parent: root, adaptiveWeight: 2, .v, .accordion, index: INDEX_BIND_LAST)
        TestWindow.new(id: OpaqueWindowId(3), parent: nested)
        TestWindow.new(id: OpaqueWindowId(4), parent: workspace.macOsNativeHiddenAppsWindowsContainer)
        second.markAsMostRecentChild()
        #expect(workspace.focusWorkspace())

        let monitors = Monitor.all.map(FrozenMonitor.init)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let written = try encoder.encode(monitors)
        let read = try JSONDecoder().decode([FrozenMonitor].self, from: written)

        #expect(try encoder.encode(read) == written)
        let frozen = try #require(read.flatMap(\.workspaces).first { $0.name == "a" })
        #expect(frozen.rootTilingNode.children.count == 3)
        #expect(frozen.rootTilingNode.layout == root.layout)
        #expect(frozen.rootTilingNode.orientation == root.orientation)
        guard case .container(let frozenNested) = frozen.rootTilingNode.children[2] else { Issue.record("not a container"); return }
        #expect(frozenNested.layout == .accordion)
        #expect(frozenNested.orientation == .v)
        guard case .window(let frozenSecond) = frozen.rootTilingNode.children[1] else { Issue.record("not a window"); return }
        #expect(frozenSecond.weight == 5)
        #expect(frozen.rootTilingNode.childIndicesInMruOrder.first == 1)
        #expect(frozen.macosUnconventionalWindows.map(\.id) == [OpaqueWindowId(4)])
        #expect(frozen.mostRecentWindowId != nil)
    }

    @Test func testAFileThatNoLongerDecodesIsRefused() {
        let old = Data(#"[{"visibleWorkspace":"a","topLeftCorner":{"x":0,"y":0}}]"#.utf8)
        #expect((try? JSONDecoder().decode([FrozenMonitor].self, from: old)) == nil)
    }
}
