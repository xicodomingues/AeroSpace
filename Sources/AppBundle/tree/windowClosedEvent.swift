import Common

@MainActor
func broadcastWindowClosed(windowId: OpaqueWindowId, workspace: Workspace?) {
    guard let workspace else { return }
    broadcastEvent(.windowClosed(windowId: windowId, workspace: workspace.name))
}
