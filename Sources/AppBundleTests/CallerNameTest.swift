@testable import Common
import Foundation
import Testing

struct CallerNameTest {
    /// The layout `sysctl(KERN_PROCARGS2)` returns: argc, the executable path, NUL padding, the words, then the environment
    private func buffer(exec: String, argv: [String], padding: Int = 3) -> [UInt8] {
        var bytes = (0 ..< 4).map { UInt8((argv.count >> (8 * $0)) & 0xff) }
        bytes += Array(exec.utf8) + [UInt8](repeating: 0, count: padding)
        for word in argv { bytes += Array(word.utf8) + [0] }
        bytes += Array("PATH=/usr/bin".utf8) + [0]
        return bytes
    }

    @Test func testParse_bashScript() {
        let raw = buffer(exec: "/opt/homebrew/bin/bash", argv: ["/opt/homebrew/bin/bash", "./glance"])
        assertEquals(parseProcArgs(raw), ["/opt/homebrew/bin/bash", "./glance"])
    }

    @Test func testParse_truncatedBufferIsRejected() {
        var raw = buffer(exec: "/bin/zsh", argv: ["zsh", "-c", "aerospace workspace 3"])
        raw.removeLast(raw.count - 12)
        assertEquals(parseProcArgs(raw), nil)
        assertEquals(parseProcArgs([1, 0]), nil)
    }

    @Test func testName_ofAScriptRunByBash() {
        let argv = parseProcArgs(buffer(exec: "/opt/homebrew/bin/bash", argv: ["/opt/homebrew/bin/bash", "./scripts/glance"]))
        assertEquals(callerName(parentProcName: "bash", argv: argv), "glance")
    }

    @Test func testName_ofAScriptRunByFishAndShWithOptions() {
        assertEquals(callerName(parentProcName: "fish", argv: ["fish", "/Users/x/bin/focus.fish"]), "focus.fish")
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "-e", "-o", "pipefail", "run.sh", "arg"]), "run.sh")
    }

    @Test func testName_ofACommandStringIsTheShell() {
        assertEquals(callerName(parentProcName: "zsh", argv: ["zsh", "-c", "aerospace workspace 3"]), "zsh")
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "-ec", "aerospace focus left"]), "bash")
    }

    @Test func testName_ofAnInteractiveShellIsTheShell() {
        assertEquals(callerName(parentProcName: "zsh", argv: ["-zsh"]), "zsh")
        assertEquals(callerName(parentProcName: "fish", argv: ["fish"]), "fish")
        assertEquals(callerName(parentProcName: "bash", argv: nil), "bash")
    }

    @Test func testName_ofANonShellParentIsItsProcessName() {
        assertEquals(callerName(parentProcName: "status_bar_host", argv: nil), "status_bar_host")
        assertEquals(callerName(parentProcName: "", argv: nil), nil)
    }
}
