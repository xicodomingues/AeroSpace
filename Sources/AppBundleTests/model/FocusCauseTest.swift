@testable import AppBundle
import AppKit
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FocusCauseTest {
    private let clock = TestClock()

    init() {
        setUpWorkspacesForTests()
        focusCauseNow = { [clock] in clock.now }
        // Heavy follow-up sessions need real apps, so they end at once and leave nothing behind; setUpWorkspacesForTests enables it again
        TrayMenuModel.shared.isEnabled = false
    }

    private func lightSession<T>(_ event: RefreshSessionEvent, cause: String? = nil, _ body: @MainActor () async throws -> T) async throws -> T {
        let result = try await runLightSession(event, .forceRun, cause: cause, body: body)
        await awaitScheduledRefreshSession()
        return result
    }

    private func cause(_ event: ServerEvent) -> [String] {
        let json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as! [String: Any]
        return json["cause"] as? [String] ?? ["<no cause field>"]
    }

    private func eventType(_ event: ServerEvent) -> String {
        let json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as! [String: Any]
        return json["_event"] as! String
    }

    /// The focus events sent while `body` runs, as (event type, cause)
    private func focusEvents(_ body: () async throws -> Void) async rethrows -> [(String, [String])] {
        var seen: [(String, [String])] = []
        broadcastObserverForTests = { [self] event in seen.append((eventType(event), cause(event))) }
        defer { broadcastObserverForTests = nil }
        try await body()
        return seen
    }

    private func listed(_ text: String, ageSeconds: TimeInterval = 0) -> CauseToken {
        let token = CauseToken()
        recordCause(text, token)
        clock.now = clock.now.addingTimeInterval(ageSeconds)
        return token
    }

    private func focusWindow(_ id: OpaqueWindowId, on workspace: String = "a") {
        Workspace.get(byName: workspace).rootTilingContainer.apply { _ = TestWindow.new(id: id, parent: $0).focusWindow() }
    }

    private func focusEmptyWorkspace(_ name: String) {
        assertEquals(Workspace.get(byName: name).focusWorkspace(), true)
    }

    // MARK: short forms

    @Test func testShortForms_ofSessionEvents() {
        assertEquals(RefreshSessionEvent.hotkeyBinding.causeEntry, "key")
        assertEquals(RefreshSessionEvent.globalObserverLeftMouseUp.causeEntry, "mouse")
        assertEquals(RefreshSessionEvent.ax("AXFocusedWindowChanged").causeEntry, "ax:AXFocusedWindowChanged")
        assertEquals(RefreshSessionEvent.menuBarButton.causeEntry, "menu-bar")
        assertEquals(RefreshSessionEvent.configAutoReload.causeEntry, "config-reload")
        assertEquals(RefreshSessionEvent.focusFollowsMouse.causeEntry, "focus-follows-mouse")
        assertEquals(RefreshSessionEvent.resetManipulatedWithMouse.causeEntry, "mouse-reset")
        assertEquals(RefreshSessionEvent.startup.causeEntry, nil)
        assertEquals(RefreshSessionEvent.socketServer(parseCmdArgs(["workspace", "3"].slice).cmdOrNil!).causeEntry, "command:workspace")
        assertEquals(RefreshSessionEvent.globalObserver(NSWorkspace.didHideApplicationNotification.rawValue).causeEntry, "app-hidden")
    }

    @Test func testShortForms_ofWorkspaceNotifications() {
        func cause(_ name: NSNotification.Name, _ app: String?) -> String { workspaceNotificationCause(name.rawValue, app: app) }
        assertEquals(cause(NSWorkspace.didActivateApplicationNotification, "com.apple.TextEdit"), "app-activated:com.apple.TextEdit")
        assertEquals(cause(NSWorkspace.didHideApplicationNotification, "x"), "app-hidden:x")
        assertEquals(cause(NSWorkspace.didUnhideApplicationNotification, "x"), "app-unhidden:x")
        assertEquals(cause(NSWorkspace.didLaunchApplicationNotification, "x"), "app-launched:x")
        assertEquals(cause(NSWorkspace.didTerminateApplicationNotification, "x"), "app-terminated:x")
        assertEquals(cause(NSWorkspace.activeSpaceDidChangeNotification, nil), "space-changed")
        assertEquals(cause(NSWorkspace.didActivateApplicationNotification, nil), "app-activated")
        assertEquals(cause(NSWorkspace.didUnhideApplicationNotification, nil), "app-unhidden")
        assertEquals(workspaceNotificationCause("NSWorkspaceDidWakeNotification", app: "x"), "observer:DidWake")
    }

    @Test func testShortForms_ofCommands() {
        func cause(_ raw: String, client: String? = nil) -> String {
            commandCause(parseCmdArgs(raw.split(separator: " ").map(String.init).slice).cmdOrNil!, client: client)
        }
        assertEquals(cause("focus --window-id 12"), "command:focus")
        assertEquals(cause("workspace 3", client: "zsh"), "command:workspace@zsh")
        assertEquals(cause("close --window-id 23563", client: "status_bar_host"), "command:close@status_bar_host")
        assertEquals(cause("workspace 3", client: "my app/x"), "command:workspace@myappx")
        assertEquals(cause("workspace 3", client: " /$"), "command:workspace")
    }

    @Test func testShortForms_ofAnEval() {
        let args = parseCmdArgs(["eval", "focus --window-id 324; close --window-id 23563"].slice).cmdOrNil!
        assertEquals(commandCause(args, client: nil), "command:focus+close")
        assertEquals(commandCause(args, client: "glance"), "command:focus+close@glance")
        let broken = parseCmdArgs(["eval", "nonsense-command"].slice).cmdOrNil!
        assertEquals(commandCause(broken, client: nil), "command:eval")
    }

    @Test func testClientName_isCleanedAndCapped() {
        assertEquals(cleanClientName("glance"), "glance")
        assertEquals(cleanClientName("hands-off2"), "hands-off2")
        assertEquals(cleanClientName("a b/c\u{e9}$d.e_f-g"), "abcd.e_f-g")
        assertEquals(cleanClientName(String(repeating: "x", count: 100))?.count, 40)
        assertEquals(
            cleanClientName(String(repeating: " ", count: 10) + String(repeating: "x", count: 39) + "yz"),
            String(repeating: "x", count: 39) + "y",
        )
        assertEquals(cleanClientName(" /$"), nil)
        assertEquals(cleanClientName(nil), nil)
    }

    // MARK: the pending list

    @Test func testList_collapsesConsecutiveEqualEntries() {
        _ = listed("key"); _ = listed("key"); _ = listed("ax:AXMoved"); _ = listed("key")
        assertEquals(takeFocusCause(), ["key", "ax:AXMoved", "key"])
    }

    @Test func testList_collapsesEqualEntriesThatOnlyAnExpiredEntrySeparates() {
        _ = listed("key")
        let cancelled = listed("ax:AXMoved")
        cancelCause(cancelled)
        clock.now = clock.now.addingTimeInterval(1)
        _ = listed("key")
        assertEquals(takeFocusCause(), ["key"])
    }

    @Test func testList_keepsTheEightNewestAfterCollapsing() {
        for i in 1 ... 12 { _ = listed("ax:\(i)"); _ = listed("ax:\(i)") }
        assertEquals(takeFocusCause(), (5 ... 12).map { "ax:\($0)" })
    }

    @Test func testList_dropsCancelledEntriesOneSecondAfterTheCancelAndEmptiesAfterTaking() {
        let old = listed("old")
        cancelCause(old)
        clock.now = clock.now.addingTimeInterval(0.5)
        let recent = listed("recent")
        cancelCause(recent)
        clock.now = clock.now.addingTimeInterval(0.5)
        assertEquals(takeFocusCause(), ["recent"])
        assertEquals(takeFocusCause(), [])
    }

    @Test func testList_aSecondCancelDoesNotRestartTheSecond() {
        let token = listed("app-activated:com.example")
        cancelCause(token)
        clock.now = clock.now.addingTimeInterval(0.6)
        cancelCause(token)
        clock.now = clock.now.addingTimeInterval(0.6)
        assertEquals(takeFocusCause(), [])
    }

    @Test func testList_keepsTheEntryOfASessionStillLiveHoweverOld() {
        _ = listed("app-activated:slow", ageSeconds: 5)
        assertEquals(takeFocusCause(), ["app-activated:slow"])
    }

    @Test func testList_aCancelledFollowUpLeavesNothing() {
        let followUp = CauseToken(isFollowUp: true)
        recordCause("key", followUp)
        cancelCause(followUp)
        assertEquals(takeFocusCause(), [])
    }

    @Test func testList_peekDoesNotEmpty() {
        _ = listed("key")
        assertEquals(peekFocusCause(), ["key"])
        assertEquals(takeFocusCause(), ["key"])
    }

    @Test func testList_aSessionWithoutAnEntryAddsNothing() {
        recordCause(nil, CauseToken())
        assertEquals(takeFocusCause(), [])
    }

    @Test func testList_holdsAtMostSixtyFourEntriesWhileNoChangeSendsThem() {
        for i in 1 ... 100 { _ = listed("ax:\(i)") }
        assertEquals(pendingCauses.map(\.text), (37 ... 100).map { "ax:\($0)" })
    }

    @Test func testSession_thatEndedWithoutSendingLeavesNothing() {
        let token = listed("command:list-windows")
        withdrawCause(token)
        assertEquals(takeFocusCause(), [])
    }

    @Test func testSession_withdrawsOnlyItsOwnEntry() {
        let first = listed("ax:AXMoved")
        _ = listed("key")
        withdrawCause(first)
        assertEquals(takeFocusCause(), ["key"])
    }

    @Test func testSession_withdrawsOnlyItsOwnEntryWhenAnotherHoldsTheSameText() {
        let first = listed("ax:AXMoved")
        _ = listed("ax:AXMoved")
        _ = listed("key")
        withdrawCause(first)
        assertEquals(takeFocusCause(), ["ax:AXMoved", "key"])
    }

    @Test func testSession_followUpOfASessionThatSentIsCountedOnce() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        let first = try await focusEvents {
            try await lightSession(.hotkeyBinding, cause: "command:focus") { focusEmptyWorkspace("b") }
        }
        #expect(!first.isEmpty)
        for (_, cause) in first { assertEquals(cause, ["command:focus"]) }
        let second = await focusEvents {
            focusEmptyWorkspace("c")
            await checkOnFocusChangedCallbacks_nonCancellable()
        }
        #expect(!second.isEmpty)
        for (_, cause) in second { assertEquals(cause, []) }
    }

    @Test func testSession_followUpIsListedUnderTheCauseOfTheSessionThatScheduledIt() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = try await runLightSession(.hotkeyBinding, .forceRun, cause: "command:focus@glance") {}
        assertEquals(peekFocusCause(), ["command:focus@glance"])
        await awaitScheduledRefreshSession()
    }

    // MARK: through the focus events

    @Test func testEvents_ofOneChangeCarryTheSameListAndTheNextStartsEmpty() async {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = listed("key")
        let first = await focusEvents {
            focusWindow(1, on: "b")
            await checkOnFocusChangedCallbacks_nonCancellable()
        }
        assertEquals(first.map(\.0), ["focus-changed", "focused-workspace-changed"])
        for (_, cause) in first { assertEquals(cause, ["key"]) }

        let second = await focusEvents {
            focusWindow(2, on: "c")
            await checkOnFocusChangedCallbacks_nonCancellable()
        }
        #expect(!second.isEmpty)
        for (_, cause) in second { assertEquals(cause, []) }
    }

    @Test func testEvents_withNoChangeLeaveTheListAlone() async {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = listed("key")
        let seen = await focusEvents { await checkOnFocusChangedCallbacks_nonCancellable() }
        assertEquals(seen.count, 0)
        assertEquals(peekFocusCause(), ["key"])
    }

    @Test func testRunCallback_readsTheListWithoutEmptyingIt() async {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = listed("key")
        let seen = await focusEvents {
            _ = await parseCommand("run-callback on-focus-changed").cmdOrDie.run(.defaultEnv, .emptyStdin)
            _ = await parseCommand("run-callback on-focused-monitor-changed").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }
        assertEquals(seen.map(\.0), ["focus-changed", "focused-monitor-changed"])
        assertEquals(seen.map(\.1), [["key"], ["key"]])
        assertEquals(peekFocusCause(), ["key"])
    }

    // MARK: light sessions

    @Test func testLightSession_commandThatChangesFocusIsInTheList() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        let seen = try await focusEvents {
            try await lightSession(.hotkeyBinding, cause: "command:focus@glance") { focusEmptyWorkspace("b") }
        }
        #expect(!seen.isEmpty)
        for (_, cause) in seen { assertEquals(cause, ["command:focus@glance"]) }
    }

    @Test func testLightSession_changeNoticedBeforeTheCommandRunsIsNotPutDownToIt() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = listed("ax:AXFocusedWindowChanged")
        focusEmptyWorkspace("b") // macOS moved the focus before the read-only command arrived
        let seen = try await focusEvents {
            try await lightSession(.socketServer(parseCmdArgs(["list-windows", "--all"].slice).cmdOrNil!)) {}
        }
        #expect(!seen.isEmpty)
        for (_, cause) in seen { assertEquals(cause, ["ax:AXFocusedWindowChanged"]) }
        assertEquals(peekFocusCause(), [])
    }

    @Test func testLightSession_followUpCancelledByADaemonCommandLeavesNoKey() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = try await runLightSession(.hotkeyBinding, .forceRun) {} // leaves its follow-up waiting
        let seen = try await focusEvents {
            try await lightSession(.hotkeyBinding, cause: "command:close@status_bar_host") { focusEmptyWorkspace("b") }
        }
        #expect(!seen.isEmpty)
        for (_, cause) in seen { assertEquals(cause, ["command:close@status_bar_host"]) }
    }

    @Test func testLightSession_followUpOfAChangeIsNotInTheNextChange() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        let first = try await focusEvents {
            _ = try await runLightSession(.hotkeyBinding, .forceRun) { focusEmptyWorkspace("b") }
        }
        for (_, cause) in first { assertEquals(cause, ["key"]) }
        let second = try await focusEvents {
            try await lightSession(.globalObserverLeftMouseUp) { focusEmptyWorkspace("c") }
        }
        #expect(!second.isEmpty)
        for (_, cause) in second { assertEquals(cause, ["mouse"]) }
    }

    @Test func testSession_cancelledActivationKeepsItsEntryForTheSessionThatReplacesIt() async {
        scheduleCancellableCompleteRefreshSession(.globalObserver("x"), cause: "app-activated:com.example")
        scheduleCancellableCompleteRefreshSession(.ax("AXFocusedWindowChanged"))
        assertEquals(peekFocusCause(), ["app-activated:com.example", "ax:AXFocusedWindowChanged"])
        clock.now = clock.now.addingTimeInterval(1)
        assertEquals(peekFocusCause(), ["ax:AXFocusedWindowChanged"])
        await awaitScheduledRefreshSession()
    }

    @Test func testLightSession_withoutAFocusChangeLeavesNothing() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        try await lightSession(.hotkeyBinding) {}
        assertEquals(peekFocusCause().filter { $0 == "key" }, [])
    }

    @Test func testLightSession_thatThrowsLeavesNothing() async {
        struct Boom: Error {}
        await checkOnFocusChangedCallbacks_nonCancellable()
        _ = try? await lightSession(.hotkeyBinding) { throw Boom() }
        assertEquals(peekFocusCause().filter { $0 == "key" }, [])
    }

    @Test func testLightSession_mouseUpIsListedBeforeItsFirstCheck() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        focusEmptyWorkspace("b") // the click activated the app on mouse-down
        let seen = try await focusEvents {
            try await lightSession(.globalObserverLeftMouseUp) {}
        }
        #expect(!seen.isEmpty)
        for (_, cause) in seen { assertEquals(cause, ["mouse"]) }
    }

    @Test func testLightSession_otherSessionsAreListedAfterTheirFirstCheck() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        focusEmptyWorkspace("b")
        let seen = try await focusEvents {
            try await lightSession(.hotkeyBinding) {}
        }
        #expect(!seen.isEmpty)
        for (_, cause) in seen { assertEquals(cause, []) }
    }

    @Test func testLightSession_startupAddsNothing() async throws {
        await checkOnFocusChangedCallbacks_nonCancellable()
        try await lightSession(.startup) { focusEmptyWorkspace("b") }
        assertEquals(peekFocusCause(), [])
    }
}
