@testable import Common
import Foundation
import Testing

struct CallerNameTest {
    /// Raw `sysctl(KERN_PROCARGS2)` bytes of a shell, recorded on macOS by a helper that the shell started and that read its
    /// parent's buffer. Cut right after the last argument, as the environment is not needed.
    private func recorded(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map {
            let start = hex.index(hex.startIndex, offsetBy: $0)
            return UInt8(hex[start ..< hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    // `./glance`, a script starting with `#!/opt/homebrew/bin/bash`
    private let bashScript = "020000002f6f70742f686f6d65627265772f62696e2f6261736800002f6f70742f686f6d65627265772f62696e2f62617368002e2f676c616e636500"
    // `zsh -c '<helper> <file>; true'`
    private let zshCommand = "030000002f62696e2f7a736800000000000000007a7368002d63002f746d702f636c617564652d7370696b652f66782f64756d70202f746d702f636c617564652d7370696b652f66782f622e62696e3b207472756500"
    // `fish focus.fish`
    private let fishScript = "020000002f6f70742f686f6d65627265772f62696e2f6669736800006669736800666f6375732e6669736800"
    // `zsh -f -i` on a pty
    private let zshInteractive = "030000002f62696e2f7a736800000000000000007a7368002d66002d6900"

    @Test func testParse_recordedBuffers() {
        assertEquals(parseProcArgs(recorded(bashScript)), ["/opt/homebrew/bin/bash", "./glance"])
        assertEquals(parseProcArgs(recorded(zshCommand))?.prefix(2).map { $0 }, ["zsh", "-c"])
        assertEquals(parseProcArgs(recorded(fishScript)), ["fish", "focus.fish"])
        assertEquals(parseProcArgs(recorded(zshInteractive)), ["zsh", "-f", "-i"])
    }

    @Test func testParse_truncatedBufferIsRejected() {
        let raw = recorded(zshCommand)
        assertEquals(parseProcArgs(Array(raw.prefix(raw.count - 70))), nil)
        assertEquals(parseProcArgs([1, 0]), nil)
    }

    @Test func testName_ofAScriptRunByBash() {
        assertEquals(callerName(parentProcName: "bash", argv: parseProcArgs(recorded(bashScript))), "glance")
    }

    @Test func testName_ofAScriptRunByFish() {
        assertEquals(callerName(parentProcName: "fish", argv: parseProcArgs(recorded(fishScript))), "focus.fish")
    }

    @Test func testName_ofACommandStringIsTheShell() {
        assertEquals(callerName(parentProcName: "zsh", argv: parseProcArgs(recorded(zshCommand))), "zsh")
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "-ec", "aerospace focus left"]), "bash")
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "-ce", "aerospace focus left"]), "sh")
    }

    @Test func testName_ofAnInteractiveShellIsTheShell() {
        assertEquals(callerName(parentProcName: "zsh", argv: parseProcArgs(recorded(zshInteractive))), "zsh")
        assertEquals(callerName(parentProcName: "zsh", argv: ["-zsh"]), "zsh")
        assertEquals(callerName(parentProcName: "bash", argv: nil), "bash")
    }

    @Test func testName_ofAScriptRunByShWithOptions() {
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "-e", "-o", "pipefail", "run.sh", "arg"]), "run.sh")
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "+x", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "--norc", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "--rcfile", "x.rc", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "-O", "extglob", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "dash", argv: ["dash", "-e", "run.sh"]), "run.sh")
    }

    @Test func testName_ofANonShellParentIsItsProcessName() {
        assertEquals(callerName(parentProcName: "status_bar_host", argv: nil), "status_bar_host")
        assertEquals(callerName(parentProcName: "", argv: nil), nil)
    }

    @Test func testReadProcArgs_readsTheTestProcessOwnArguments() {
        let argv = readProcArgs(pid: getpid())
        #expect(argv?.first?.isEmpty == false)
        #expect(argv?.count == CommandLine.arguments.count)
    }

    @Test func testName_ofAShellGivenALongCommandOptionIsTheShell() {
        assertEquals(callerName(parentProcName: "fish", argv: ["fish", "--command", "aerospace focus --window-id 12"]), "fish")
        assertEquals(callerName(parentProcName: "fish", argv: ["fish", "--command=x/y"]), "fish")
    }

    @Test func testParse_aBufferCutInsideAWordIsRejected() {
        let raw = recorded(fishScript)
        assertEquals(parseProcArgs(Array(raw.prefix(raw.count - 3))), nil)
    }

    @Test func testName_ofFishGivenItsCommandAsOneWordIsFish() {
        assertEquals(callerName(parentProcName: "fish", argv: ["fish", "--command=cmd", "extra"]), "fish")
    }

    @Test func testName_ofAScriptRunByBashOrZshWithNoclobberIsTheScript() {
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "-C", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "zsh", argv: ["zsh", "-C", "run.sh"]), "run.sh")
        assertEquals(callerName(parentProcName: "fish", argv: ["fish", "-C", "set x 1", "run.fish"]), "run.fish")
    }

    @Test func testName_ofAShellReadingItsScriptFromStdinIsTheShell() {
        assertEquals(callerName(parentProcName: "bash", argv: ["bash", "-s", "arg"]), "bash")
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "-s"]), "sh")
        assertEquals(callerName(parentProcName: "sh", argv: ["sh", "-es", "arg"]), "sh")
    }
}
