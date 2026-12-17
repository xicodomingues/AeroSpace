@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct AssignNextWindowTest {
    private let brave = TestApp(pid: 500, bundleId: "com.brave.Browser")
    private let otherBrave = TestApp(pid: 600, bundleId: "com.brave.Browser")
    private let edit = TestApp(pid: 700, bundleId: "com.apple.TextEdit")
    private let clock = TestClock()

    init() {
        setUpWorkspacesForTests()
        assignNextWindowNow = { [clock] in clock.now }
    }

    private func parsedArgs(_ args: String) -> AssignNextWindowCmdArgs {
        let raw = ["assign-next-window"] + args.split(separator: " ").map(String.init)
        return parseCmdArgs(StrArrSlice.new(raw, 0 ..< raw.count).orDie()).cmdOrNil as! AssignNextWindowCmdArgs
    }

    private func assign(_ args: String) async {
        await parseCommand("assign-next-window \(args)").cmdOrDie.run(.defaultEnv, .emptyStdin)
    }

    private func detect(_ id: OpaqueWindowId, app: TestApp, floating: Bool = false) async -> TestWindow {
        let focused = Workspace.get(byName: "home")
        let parent: NonLeafTreeNodeObject = floating ? focused.floatingWindowsContainer : focused.rootTilingContainer
        let window = TestWindow.new(id: id, parent: parent, app: app)
        await runOnWindowDetected(ifConventional: window)
        return window
    }

    private func tiles(_ workspace: String) -> [OpaqueWindowId] {
        Workspace.get(byName: workspace).rootTilingContainer.children.compactMap { ($0 as? Window)?.windowId }
    }

    private func focusWorkspace() {
        assertEquals(TestWindow.new(id: 1, parent: Workspace.get(byName: "home").rootTilingContainer).focusWindow(), true)
    }

    // MARK: parsing

    @Test func testParse_acceptsEveryForm() {
        let full = parsedArgs("--app-id com.apple.TextEdit --pid 42 --timeout 2.5 --fill 8")
        assertEquals(full.appId, "com.apple.TextEdit")
        assertEquals(full.pid, 42)
        assertEquals(full.timeoutSeconds, 2.5)
        assertEquals(full.fill, true)
        assertEquals(full.keepFocus, false)
        assertEquals(full.cancel, false)
        assertEquals(parsedArgs("--keep-focus 8").keepFocus, true)
        assertEquals(full.target.val.raw, "8")

        let bare = parsedArgs("8")
        assertEquals(bare.appIdOrAny, "*")
        assertEquals(bare.timeoutOrDefault, 5)

        let cancel = parsedArgs("--app-id x --cancel 8")
        assertEquals(cancel.cancel, true)
        assertEquals(parsedArgs("8 --app-id x").appId, "x")
        assertEquals(parsedArgs("--app-id * -- 8").appIdOrAny, "*")
    }

    @Test func testParse_theDaemonsCommandWords() {
        let one = parsedArgs("--app-id com.brave.Browser --pid 4242 --timeout 15 --fill 8")
        assertEquals([one.appId, one.target.val.raw], ["com.brave.Browser", "8"])
        assertEquals(one.pid, 4242)
        assertEquals(one.timeoutSeconds, 15)
        assertEquals(one.fill, true)
        assertEquals(one.cancel, false)

        let two = parsedArgs("--app-id com.apple.TextEdit --timeout 13 9")
        assertEquals([two.appId, two.target.val.raw], ["com.apple.TextEdit", "9"])
        assertEquals(two.pid, nil)
        assertEquals(two.timeoutSeconds, 13)
        assertEquals(two.fill, false)

        let three = parsedArgs("--app-id com.brave.Browser --pid 4242 --cancel 8")
        assertEquals([three.appId, three.target.val.raw], ["com.brave.Browser", "8"])
        assertEquals(three.pid, 4242)
        assertEquals(three.cancel, true)

        let four = parsedArgs("--app-id com.apple.TextEdit --cancel 9")
        assertEquals(four.pid, nil)
        assertEquals(four.cancel, true)
        assertEquals(four.target.val.raw, "9")

        assertEquals(parsedArgs("b").target.val.raw, "b")
    }

    @Test func testParse_refusesBadForms() {
        for bad in [
            "assign-next-window",
            "assign-next-window --pid x 8",
            "assign-next-window --timeout 0 8",
            "assign-next-window --timeout -1 8",
            "assign-next-window --timeout soon 8",
            "assign-next-window --app-id",
            "assign-next-window --cancel --fill 8",
            "assign-next-window --cancel --timeout 3 8",
            "assign-next-window --cancel --keep-focus 8",
            "assign-next-window 8 9",
        ] {
            #expect(parseCommand(bad).errorOrNil != nil, "\(bad)")
        }
    }

    // MARK: assignment

    @Test func testHiddenWorkspace_windowMovesAndOtherTilesKeepTheirSizes() async {
        let focused = Workspace.get(byName: "home")
        let first = TestWindow.new(id: 1, parent: focused.rootTilingContainer, adaptiveWeight: 1)
        let second = TestWindow.new(id: 2, parent: focused.rootTilingContainer, adaptiveWeight: 3)
        assertEquals(first.focusWindow(), true)
        await assign("--app-id com.apple.TextEdit 8")

        let window = TestWindow.new(id: 3, parent: focused.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, app: edit)
        await runOnWindowDetected(ifConventional: window)

        assertEquals(tiles("8"), [3])
        assertEquals(tiles("home"), [1, 2])
        let orientation = focused.rootTilingContainer.orientation
        assertEquals(first.getWeight(orientation), 1)
        assertEquals(second.getWeight(orientation), 3)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(focused.isVisible, true)
        assertEquals(Workspace.get(byName: "8").isVisible, false)
    }

    @Test func testEventNamesTheAssignedWorkspace() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        var seen: [String] = []
        broadcastObserverForTests = { event in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            seen.append(String(decoding: (try? encoder.encode(event)) ?? Data(), as: UTF8.self))
        }
        defer { broadcastObserverForTests = nil }

        _ = await detect(2, app: edit)

        assertEquals(seen.filter { $0.contains("window-detected") }.count, 1)
        #expect(seen.first { $0.contains("window-detected") }?.contains(#""workspace":"8""#) == true, "\(seen)")
    }

    @Test func testSecondWindowOfTheAppStaysOnTheFocusedWorkspace() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        _ = await detect(2, app: edit)
        _ = await detect(3, app: edit)

        assertEquals(tiles("8"), [2])
        assertEquals(tiles("home"), [1, 3])
    }

    @Test func testAnotherProcessOfTheSameAppUsesNoRecordAndLeavesItHeld() async {
        focusWorkspace()
        await assign("--app-id com.brave.Browser --pid 500 8")
        _ = await detect(2, app: otherBrave)
        assertEquals(tiles("8"), [])
        assertEquals(tiles("home"), [1, 2])

        _ = await detect(3, app: brave)
        assertEquals(tiles("8"), [3])
    }

    @Test func testAnotherAppUsesNoRecord() async {
        focusWorkspace()
        await assign("--app-id com.brave.Browser 8")
        _ = await detect(2, app: edit)
        assertEquals(tiles("home"), [1, 2])
    }

    @Test func testWildcardAppTakesAnyApp() async {
        focusWorkspace()
        await assign("8")
        _ = await detect(2, app: edit)
        assertEquals(tiles("8"), [2])
    }

    @Test func testTwoRecordsForOneAppServeWindowsInOrder() async {
        focusWorkspace()
        await assign("--app-id com.brave.Browser 8")
        await assign("--app-id com.brave.Browser 9")
        _ = await detect(2, app: brave)
        _ = await detect(3, app: brave)
        _ = await detect(4, app: brave)

        assertEquals(tiles("8"), [2])
        assertEquals(tiles("9"), [3])
        assertEquals(tiles("home"), [1, 4])
    }

    @Test func testFloatingWindowIsAssignedToTheFloatingContainer() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let dialog = await detect(2, app: edit, floating: true)

        assertEquals(Workspace.get(byName: "8").floatingWindows.map(\.windowId), [2])
        assertEquals(dialog.nodeWorkspace?.name, "8")
        assertEquals(Workspace.get(byName: "home").floatingWindows, [])
    }

    @Test func testPopupUsesNoRecord() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let popup = TestWindow.new(id: 2, parent: macosPopupWindowsContainer, app: edit)
        await runOnWindowDetected(ifConventional: popup)
        assertEquals(popup.parent === macosPopupWindowsContainer, true)

        _ = await detect(3, app: edit)
        assertEquals(tiles("8"), [3])
    }

    @Test func testMinimizedWindowUsesNoRecord() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let minimized = TestWindow.new(id: 2, parent: macosMinimizedWindowsContainer, app: edit)
        await runOnWindowDetected(ifConventional: minimized)
        assertEquals(minimized.parent === macosMinimizedWindowsContainer, true)
        assertEquals(global_assignedWindows.count, 1)
    }

    @Test func testRunCallbackDoesNotConsumeARecord() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let window = TestWindow.new(id: 2, parent: Workspace.get(byName: "home").rootTilingContainer, app: edit)
        _ = await onWindowDetected(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, window)

        assertEquals(global_assignedWindows.count, 1)
        assertEquals(tiles("8"), [])
    }

    @Test func testNoWindowMovedEventAndOneDetectedEvent() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        var seen: [String] = []
        broadcastObserverForTests = { event in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            seen.append(String(decoding: (try? encoder.encode(event)) ?? Data(), as: UTF8.self))
        }
        defer { broadcastObserverForTests = nil }

        _ = await detect(2, app: edit)

        assertEquals(seen.count, 1)
        #expect(seen.first?.contains("window-detected") == true, "\(seen)")
    }

    @Test func testNothingIsAppliedDuringStartup() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        _ = await $refreshSessionEvent.withValue(.startup) { await detect(2, app: edit) }

        assertEquals(tiles("8"), [])
        assertEquals(global_assignedWindows.count, 1)
    }

    // MARK: lifetime

    @Test func testExpiredRecordAffectsNoWindow() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --timeout 3 8")
        clock.now = clock.now.addingTimeInterval(4)
        _ = await detect(2, app: edit)

        assertEquals(tiles("8"), [])
        assertEquals(tiles("home"), [1, 2])
        assertEquals(global_assignedWindows.count, 0)
    }

    @Test func testRecordIsLiveBeforeItsDeadline() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --timeout 3 8")
        clock.now = clock.now.addingTimeInterval(2.9)
        _ = await detect(2, app: edit)
        assertEquals(tiles("8"), [2])
    }

    @Test func testDefaultTimeoutIsFiveSeconds() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        clock.now = clock.now.addingTimeInterval(4.9)
        await assign("--app-id com.brave.Browser 9") // runs the lazy expiry
        assertEquals(global_assignedWindows.count, 2)
        clock.now = clock.now.addingTimeInterval(0.2)
        _ = await detect(2, app: edit)
        assertEquals(tiles("8"), [])
    }

    @Test func testRunningTheCommandDropsExpiredRecords() async {
        await assign("--timeout 1 8")
        clock.now = clock.now.addingTimeInterval(2)
        await assign("9")
        assertEquals(global_assignedWindows.map(\.workspace), ["9"])
    }

    @Test func testCancelWithdrawsTheRecord() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        await assign("--app-id com.apple.TextEdit --cancel 8")
        _ = await detect(2, app: edit)

        assertEquals(tiles("8"), [])
        assertEquals(tiles("home"), [1, 2])
    }

    @Test func testCancelOnlyDropsTheMatchingRecord() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --pid 700 8")
        await assign("--app-id com.apple.TextEdit --pid 700 9")
        await assign("--app-id com.apple.TextEdit --pid 701 --cancel 8")
        await assign("--app-id com.apple.TextEdit --pid 700 --cancel 9")
        assertEquals(global_assignedWindows.map(\.workspace), ["8"])
    }

    @Test func testRecordSurvivesReloadConfig() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        await parseCommand("reload-config --no-gui").cmdOrDie.run(.defaultEnv, .emptyStdin)
        _ = await detect(2, app: edit)
        assertEquals(tiles("8"), [2])
    }

    @Test func testTheCommandSucceedsQuietly() async {
        let result = await parseCommand("assign-next-window 8").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(result.stdout, [])
        assertEquals(result.stderr, [])
    }

    // MARK: --fill

    @Test func testFill_hiddenWorkspaceGetsPositionThenSize() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --fill 8")
        let window = await detect(2, app: edit)

        let area = mainMonitorInfo.visibleRectPaddedByOuterGaps
        let corner = mainMonitorInfo.visibleRect.bottomRightCorner - Point(x: 1, y: 1)
        assertEquals(window.setAxFrameCalls.count, 2)
        assertEquals(window.setAxFrameCalls[0].topLeft, corner)
        assertEquals(window.setAxFrameCalls[0].size, nil)
        assertEquals(window.setAxFrameCalls[1].topLeft, nil)
        assertEquals(window.setAxFrameCalls[1].size, CGSize(width: area.width, height: area.height - 1))
    }

    @Test func testFill_floatingWindowIsMovedButNotResized() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --fill 8")
        let dialog = await detect(2, app: edit, floating: true)

        assertEquals(Workspace.get(byName: "8").floatingWindows.map(\.windowId), [2])
        assertEquals(dialog.setAxFrameCalls.count, 0)
    }

    @Test func testFill_notAskedLeavesTheSizeAlone() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let window = await detect(2, app: edit)
        assertEquals(window.setAxFrameCalls.count, 0)
    }

    @Test func testFill_shownWorkspaceLeavesTheSizeAlone() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --fill home")
        let elsewhere = TestWindow.new(id: 2, parent: Workspace.get(byName: "elsewhere").rootTilingContainer, app: edit)
        await runOnWindowDetected(ifConventional: elsewhere)

        assertEquals(tiles("home"), [1, 2])
        assertEquals(elsewhere.setAxFrameCalls.count, 0)
    }

    private func assignedWindowOnHiddenWorkspace() async -> TestWindow {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --keep-focus 8")
        return await detect(2, app: edit)
    }

    @Test func testFocusTaken_byAnAssignedWindowIsHandedBackToTheOwnersWindow() async {
        let window = await assignedWindowOnHiddenWorkspace()
        edit.focusedWindow = window

        assertEquals(refusesAssignedFocus(window), true)

        assertEquals(TestApp.shared.focusedWindow?.windowId, 1)
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(Workspace.get(byName: "8").isVisible, false)
    }

    @Test func testFocusTaken_tenSecondsAfterDetectionIsLetThrough() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --keep-focus 8")
        clock.now += 3
        let window = await detect(2, app: edit)
        clock.now += 9.9
        assertEquals(refusesAssignedFocus(window), true)

        clock.now += 0.1

        assertEquals(refusesAssignedFocus(window), false)
    }

    @Test func testFocusTaken_anEleventhTimeIsLetThrough() async {
        let window = await assignedWindowOnHiddenWorkspace()
        for _ in 0 ..< 10 { assertEquals(refusesAssignedFocus(window), true) }

        assertEquals(refusesAssignedFocus(window), false)
    }

    @Test func testFocusTaken_onceItsWorkspaceIsShownIsLetThrough() async {
        let window = await assignedWindowOnHiddenWorkspace()
        assertEquals(Workspace.get(byName: "8").focusWorkspace(), true)

        assertEquals(refusesAssignedFocus(window), false)
    }

    @Test func testFocusTaken_byAWindowAssignedToTheShownWorkspaceIsLetThrough() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit --keep-focus home")
        let window = await detect(2, app: edit)

        assertEquals(refusesAssignedFocus(window), false)
        assertEquals(Workspace.get(byName: "9").focusWorkspace(), true)
        assertEquals(refusesAssignedFocus(window), false)
    }

    @Test func testFocusTaken_byAWindowWhoseRecordHadNoKeepFocusIsLetThrough() async {
        focusWorkspace()
        await assign("--app-id com.apple.TextEdit 8")
        let window = await detect(2, app: edit)

        assertEquals(refusesAssignedFocus(window), false)
    }

    @Test func testFocusTaken_onAnEmptyFocusedWorkspaceIsStillRefused() async {
        assertEquals(Workspace.get(byName: "home").focusWorkspace(), true)
        await assign("--app-id com.apple.TextEdit --keep-focus 8")
        let window = await detect(2, app: edit)

        assertEquals(refusesAssignedFocus(window), true)

        assertEquals(globalFocus.workspace.name, "home")
        assertEquals(Workspace.get(byName: "8").isVisible, false)
        assertEquals(TestApp.shared.focusedWindow?.windowId, nil)
    }

    @Test func testFocusTaken_reportedByTheFocusCacheMovesNoFocus() async {
        let window = await assignedWindowOnHiddenWorkspace()
        updateFocusCache(nil)

        updateFocusCache(window)

        assertEquals(globalFocus.windowOrNil?.windowId, 1)
        assertEquals(Workspace.get(byName: "8").isVisible, false)
        assertEquals(TestApp.shared.focusedWindow?.windowId, 1)
        assertEquals(global_assignedFocusGuards[window.windowId]?.refusalsLeft, 9)
    }

    @Test func testFocusTaken_byAWindowNobodyAssignedIsLetThrough() async {
        focusWorkspace()
        let window = TestWindow.new(id: 2, parent: Workspace.get(byName: "8").rootTilingContainer, app: edit)

        assertEquals(refusesAssignedFocus(window), false)
    }
}

@MainActor
final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
}
