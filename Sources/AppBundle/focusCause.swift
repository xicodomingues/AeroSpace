import AppKit
import Common

@MainActor var focusCauseNow: () -> Date = { Date() }

/// Identity of one refresh session in the pending list
@MainActor
final class CauseToken {
    /// A heavy session scheduled by a light one: its cause is already listed by the light session
    let isFollowUp: Bool
    /// Set when the session is cancelled; the entry of a live session never expires
    var cancelledAt: Date?

    init(isFollowUp: Bool = false) { self.isFollowUp = isFollowUp }
}

struct PendingCause {
    let token: CauseToken
    let text: String
}

@MainActor var pendingCauses: [PendingCause] = []
private let maxPendingCauses = 64
private let maxSentCauses = 8
private let maxCauseAge: TimeInterval = 1

@MainActor
func recordCause(_ text: String?, _ token: CauseToken) {
    guard let text else { return }
    pendingCauses.append(PendingCause(token: token, text: text))
    if pendingCauses.count > maxPendingCauses { pendingCauses.removeFirst(pendingCauses.count - maxPendingCauses) }
}

/// A cancelled follow-up leaves no entry; any other cancelled session keeps it for one second, so the
/// session that replaces it can still report it
@MainActor
func cancelCause(_ token: CauseToken) {
    if token.isFollowUp {
        withdrawCause(token)
    } else if token.cancelledAt == nil {
        token.cancelledAt = focusCauseNow()
    }
}

/// A session that ran to its end leaves no entry: one that sent a focus event had its entry emptied out
/// with the list, and one that did not never caused a change. A cancelled session never calls this
@MainActor
func withdrawCause(_ token: CauseToken) {
    pendingCauses.removeAll { $0.token === token }
}

@MainActor
func peekFocusCause() -> [String] {
    let now = focusCauseNow()
    var result: [String] = []
    for entry in pendingCauses where entry.token.cancelledAt.map({ now.timeIntervalSince($0) < maxCauseAge }) ?? true && entry.text != result.last {
        result.append(entry.text)
    }
    return Array(result.suffix(maxSentCauses))
}

/// Hands the list to the focus events about to be sent and empties it
@MainActor
func takeFocusCause() -> [String] {
    let result = peekFocusCause()
    pendingCauses = []
    return result
}

extension RefreshSessionEvent {
    var isLeftMouseUp: Bool {
        if case .globalObserverLeftMouseUp = self { return true } else { return false }
    }

    /// nil for a startup session, which sends no focus events
    @MainActor var causeEntry: String? {
        switch self {
            case .startup: nil
            case .hotkeyBinding: "key"
            case .socketServer(let args): commandCause(args, client: nil)
            case .globalObserverLeftMouseUp: "mouse"
            case .globalObserver(let name): workspaceNotificationCause(name, app: nil)
            case .ax(let name): "ax:\(name)"
            case .menuBarButton: "menu-bar"
            case .configAutoReload: "config-reload"
            case .focusFollowsMouse: "focus-follows-mouse"
            case .resetManipulatedWithMouse: "mouse-reset"
        }
    }
}

extension NSRunningApplication {
    var causeName: String? { bundleIdentifier ?? executableURL?.lastPathComponent }
}

func workspaceNotificationCause(_ notificationName: String, app: String?) -> String {
    let suffix = app.map { ":\($0)" } ?? ""
    switch notificationName {
        case NSWorkspace.didActivateApplicationNotification.rawValue: return "app-activated\(suffix)"
        case NSWorkspace.didHideApplicationNotification.rawValue: return "app-hidden\(suffix)"
        case NSWorkspace.didUnhideApplicationNotification.rawValue: return "app-unhidden\(suffix)"
        case NSWorkspace.didLaunchApplicationNotification.rawValue: return "app-launched\(suffix)"
        case NSWorkspace.didTerminateApplicationNotification.rawValue: return "app-terminated\(suffix)"
        case NSWorkspace.activeSpaceDidChangeNotification.rawValue: return "space-changed"
        default:
            var name = notificationName.removePrefix("NSWorkspace")
            if name.hasSuffix("Notification") { name.removeLast("Notification".count) }
            return "observer:\(name)"
    }
}

@MainActor
func commandCause(_ args: any CmdArgs, client: String?) -> String {
    let verbs: [String]
    if let eval = args as? EvalCmdArgs {
        let commands = parseCommand(eval.shellExpr.val, allowExecAndForget: false, allowEval: false).cmdOrNil?.flatten() ?? []
        verbs = commands.map { type(of: $0.args).info.kind.rawValue }
    } else {
        verbs = [type(of: args).info.kind.rawValue]
    }
    let verb = verbs.isEmpty ? "eval" : verbs.joined(separator: "+")
    guard let client = cleanClientName(client) else { return "command:\(verb)" }
    return "command:\(verb)@\(client)"
}

/// Keeps ASCII letters, digits, `.`, `_` and `-`, at most 40 of them. An empty result is no name
func cleanClientName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let kept = raw.unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || ("0" ... "9").contains($0) || ".-_".unicodeScalars.contains($0)) }
    let name = String(String.UnicodeScalarView(kept.prefix(40)))
    return name.isEmpty ? nil : name
}
