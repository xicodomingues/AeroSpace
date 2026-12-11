import AppKit
import Common

/// The layout on disk, so that a restart of AeroSpace puts every window back.
///
/// AeroSpace keeps no state of its own across a restart: every window is detected again and placed by
/// on-window-detected or on the focused workspace. The world is written here after each refresh that changed
/// it, and read once at startup into the closed windows cache, which then restores each window as it is
/// detected (the lock screen mechanism). Window ids are CGWindowIDs: they survive a restart of AeroSpace but
/// not a reboot, so a file from another boot is ignored.
///
/// The file is the closed windows cache's own types (FrozenMonitor and what it holds) through Codable, with
/// no copy of their fields here: a field upstream adds is saved and restored without a change in this file.
/// A file whose shape no longer decodes is ignored (logged), never half-applied.
@MainActor enum PersistedLayout {
    private static var lastWritten: Data? = nil
    /// Set once startup is over: before that the world is still being put together.
    static var isSavingEnabled = false
    /// The workspace that had focus in the file read at startup.
    private(set) static var focusedWorkspaceAtLoad: String? = nil
    /// A window of the file read at startup was found and put back. A file from this boot whose windows are
    /// all gone (logout and login, everything closed) restores nothing, and is no restored layout.
    private(set) static var didRestore = false
    private static var isLoaded = false

    private static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/bobko.aerospace")
    }
    private static var file: URL { dir.appending(path: "layout.json") }
    /// Exists while the running AeroSpace started from a saved layout and put at least one of its windows
    /// back. For after-startup-command scripts that seed a default layout and must leave a restored one alone.
    private static var restoredMarker: URL { dir.appending(path: "layout-restored") }

    static func saveIfChanged() {
        if !isSavingEnabled || experimentalNativeTabs { return }
        // Asleep or locked, accessibility is blank and the tree may be missing windows that still exist.
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId { return }
        let monitors = Monitor.all.map(FrozenMonitor.init)
        // Nothing worth a restore, and an empty world must not replace a good one (all windows gone at once
        // is how a failed read looks).
        if monitors.allSatisfy({ $0.windowIds.isEmpty }) { return }
        let dto = Dto(bootTime: bootTime(), focusedWorkspace: globalFocus.workspace.name, monitors: monitors)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(dto), data != lastWritten else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            lastWritten = data
        } catch {
            aeroDebugLog("layout not saved: \(error)")
        }
    }

    /// The saved world, when the file is from this boot.
    static func load() -> FrozenWorld? {
        try? FileManager.default.removeItem(at: restoredMarker)
        // With native tabs on, window ids are counted per run and mean nothing after a restart.
        if experimentalNativeTabs { return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        let dto: Dto
        do {
            dto = try JSONDecoder().decode(Dto.self, from: data)
        } catch {
            aeroDebugLog("layout file ignored, it does not decode: \(error)")
            return nil
        }
        if dto.bootTime != bootTime() { return nil }
        let ids = dto.monitors.flatMap(\.windowIds).toSet()
        if ids.isEmpty { return nil }
        focusedWorkspaceAtLoad = dto.focusedWorkspace
        isLoaded = true
        aeroDebugLog("layout loaded: \(ids.count) windows on \(dto.monitors.count) monitors")
        return FrozenWorld(monitors: dto.monitors, windowIds: ids)
    }

    /// Called for each window the closed windows cache puts back.
    static func windowRestored() {
        if !isLoaded || didRestore || isSavingEnabled { return }
        didRestore = true
        FileManager.default.createFile(atPath: restoredMarker.path, contents: nil)
        aeroDebugLog("layout restored from the saved file")
    }

    private static func bootTime() -> Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        return sysctl(&mib, 2, &tv, &size, nil, 0) == 0 ? tv.tv_sec : 0
    }

    private struct Dto: Codable {
        let bootTime: Int
        let focusedWorkspace: String
        let monitors: [FrozenMonitor]
    }
}

private extension FrozenTreeNode {
    var windowIds: [OpaqueWindowId] {
        switch self {
            case .window(let w): [w.id]
            case .container(let c): c.children.flatMap(\.windowIds)
        }
    }
}

private extension FrozenMonitor {
    var windowIds: [OpaqueWindowId] {
        workspaces.flatMap {
            $0.rootTilingNode.children.flatMap(\.windowIds) + $0.floatingWindows.map(\.id) + $0.macosUnconventionalWindows.map(\.id)
        }
    }
}
