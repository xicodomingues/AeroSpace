import AppKit
import Common

struct AssignNextWindowCommand: Command {
    let args: AssignNextWindowCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        dropExpiredAssignments()
        let workspace = args.target.val.raw
        if args.cancel {
            let match = global_assignedWindows.firstIndex {
                $0.appId == args.appIdOrAny && $0.pid == args.pid && $0.workspace == workspace
            }
            if let match { global_assignedWindows.remove(at: match) }
            return .succ
        }
        global_assignedWindows.append(AssignedWindow(
            appId: args.appIdOrAny,
            pid: args.pid,
            workspace: workspace,
            fill: args.fill,
            keepFocus: args.keepFocus,
            deadline: assignNextWindowNow().addingTimeInterval(args.timeoutOrDefault),
        ))
        return .succ
    }
}

struct AssignedWindow {
    let appId: String
    let pid: Int32?
    let workspace: String
    let fill: Bool
    let keepFocus: Bool
    let deadline: Date
}

/// A global like `global_layoutForNextDetectedWindow`: it survives `reload-config`
@MainActor var global_assignedWindows: [AssignedWindow] = []
@MainActor var assignNextWindowNow: () -> Date = { Date() }

@MainActor
private func dropExpiredAssignments() {
    let now = assignNextWindowNow()
    global_assignedWindows.removeAll { $0.deadline <= now }
}

/// Runs before the `window-detected` event, so the event names the assigned workspace
@MainActor
func applyAssignedWorkspace(to window: Window) {
    switch window.windowParentCases {
        case .tilingContainer, .floatingWindowsContainer: break
        // Moving a minimized or fullscreen window would bind it back into the layout
        default: return
    }
    if isStartup { return } // windows that already existed are not new
    dropExpiredAssignments()
    let appId = window.app.rawAppBundleId
    guard let index = global_assignedWindows.firstIndex(where: {
        ($0.appId == "*" || $0.appId == appId) && ($0.pid == nil || $0.pid == window.app.pid)
    }) else { return }
    let record = global_assignedWindows.remove(at: index)
    let workspace = Workspace.get(byName: record.workspace)
    let isFloating = window.isFloating
    if window.nodeWorkspace !== workspace {
        // Unbound first: a bind that starts from the focused workspace would send window-moved before window-detected
        window.unbindFromParent()
        window.bind(to: isFloating ? workspace.floatingWindowsContainer : workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    // A floating window keeps the size it is parked at, so only tiles are filled
    if record.fill && !isFloating && !workspace.isVisible {
        parkFilled(window, workspace)
    }
    if record.keepFocus && workspace !== globalFocus.workspace {
        global_assignedFocusGuards[window.windowId] = AssignedFocusGuard(
            deadline: assignNextWindowNow().addingTimeInterval(assignedFocusGuardSpan),
            refusalsLeft: assignedFocusRefusals,
        )
    }
}

/// An app whose new window takes the native focus would otherwise make `updateFocusCache` show the workspace the
/// window was assigned to, or move the focus to the monitor showing it. Capped, so an app that keeps taking it wins in the end instead of fighting forever
struct AssignedFocusGuard {
    let deadline: Date
    var refusalsLeft: Int
}

@MainActor var global_assignedFocusGuards: [OpaqueWindowId: AssignedFocusGuard] = [:]
let assignedFocusGuardSpan: TimeInterval = 10
let assignedFocusRefusals = 10

/// True when the native focus on `window` is refused; it is handed back to the focused window when there is one
@MainActor
func refusesAssignedFocus(_ window: Window) -> Bool {
    let now = assignNextWindowNow()
    global_assignedFocusGuards = global_assignedFocusGuards.filter { $0.value.deadline > now }
    guard var guarded = global_assignedFocusGuards[window.windowId], guarded.refusalsLeft > 0,
          let workspace = window.nodeWorkspace, workspace !== globalFocus.workspace
    else { return false }
    guarded.refusalsLeft -= 1
    global_assignedFocusGuards[window.windowId] = guarded
    // Else a hand-back to another window of the same app only activates the app, which leaves the new window key
    (window.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = window.windowId
    globalFocus.windowOrNil?.nativeFocus()
    return true
}

@MainActor
private func parkFilled(_ window: Window, _ workspace: Workspace) {
    let monitor = workspace.workspaceMonitorInfo
    let area = monitor.visibleRectPaddedByOuterGaps
    let size = CGSize(width: area.width, height: area.height - 1) // as layoutWorkspace sizes it
    let origin: Point
    switch optimalHideCorner(of: monitor) {
        case .bottomLeftCorner:
            origin = monitor.visibleRect.bottomLeftCorner + Point(x: 1 - size.width, y: -1)
        case .bottomRightCorner:
            origin = monitor.visibleRect.bottomRightCorner - Point(x: 1, y: 1)
    }
    window.setAxFramePositionThenSize(origin, size)
}

extension Window {
    /// Position first: the window then grows away from the screen. `setAxFrame` sets the size first
    @MainActor
    fileprivate func setAxFramePositionThenSize(_ topLeft: Point, _ size: CGSize) {
        if let mac = self as? MacWindow {
            mac.macApp.setAxFramePositionThenSize(windowId, topLeft, size)
        } else {
            setAxFrame(topLeft, nil)
            setAxFrame(nil, size)
        }
    }
}

/// Same choice as the one in `layoutWorkspaces`, which keeps it in a local
@MainActor
private func optimalHideCorner(of monitor: MonitorInfo) -> OptimalHideCorner {
    let monitors = globalUnsortedMonitorInfos
    let xOff = monitor.width * 0.1
    let yOff = monitor.height * 0.1
    let brc1 = monitor.rect.bottomRightCorner + Point(x: 2, y: -yOff)
    let brc2 = monitor.rect.bottomRightCorner + Point(x: -xOff, y: 2)
    let brc3 = monitor.rect.bottomRightCorner + Point(x: 2, y: 2)
    let blc1 = monitor.rect.bottomLeftCorner + Point(x: -2, y: -yOff)
    let blc2 = monitor.rect.bottomLeftCorner + Point(x: xOff, y: 2)
    let blc3 = monitor.rect.bottomLeftCorner + Point(x: -2, y: 2)
    func contains(_ monitor: MonitorInfo, _ point: Point) -> Int { monitor.rect.contains(point) ? 1 : 0 }
    let important = 10
    return monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
        monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
        ? .bottomLeftCorner
        : .bottomRightCorner
}
