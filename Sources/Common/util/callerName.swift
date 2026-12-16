import Darwin
import Foundation

private let shellNames: Set<String> = ["bash", "zsh", "sh", "dash", "fish"]
// Shell options that take the next word as their value
private let shellOptionsWithValue: Set<String> = ["-o", "+o", "-O", "+O", "--rcfile", "--init-file", "-C", "--init-command"]

/// The name the CLI gives its caller: the parent process, or for a shell running a script, the script's file name.
/// `argv` is the parent's argument vector, `nil` when it can't be read.
public func callerName(parentProcName: String, argv: [String]?) -> String? {
    guard shellNames.contains(parentProcName) else { return parentProcName.isEmpty ? nil : parentProcName }
    guard let argv else { return parentProcName }
    var words = argv.dropFirst().makeIterator()
    while let word = words.next() {
        if shellOptionsWithValue.contains(word) { _ = words.next(); continue }
        if word.hasPrefix("--") { continue }
        if word.hasPrefix("-") || word.hasPrefix("+") {
            if word.hasPrefix("-"), word.dropFirst().contains("c") { return parentProcName }
            continue
        }
        return scriptBaseName(word)
    }
    return parentProcName
}

private func scriptBaseName(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

/// Splits the buffer `sysctl(KERN_PROCARGS2)` returns: an Int32 argc, the executable path, padding NULs, then argc NUL-terminated words
public func parseProcArgs(_ buffer: [UInt8]) -> [String]? {
    guard buffer.count > MemoryLayout<Int32>.size else { return nil }
    let argc = (0 ..< 4).reduce(0) { $0 | Int(buffer[$1]) << (8 * $1) } // host byte order, little endian on every Mac
    var i = MemoryLayout<Int32>.size
    while i < buffer.count && buffer[i] != 0 { i += 1 }
    while i < buffer.count && buffer[i] == 0 { i += 1 }
    var words: [String] = []
    while words.count < argc && i < buffer.count {
        let start = i
        while i < buffer.count && buffer[i] != 0 { i += 1 }
        words.append(String(decoding: buffer[start ..< i], as: UTF8.self))
        i += 1
    }
    return words.count == argc ? words : nil
}

public func readProcArgs(pid: pid_t) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard unsafe sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard unsafe sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    return parseProcArgs(Array(buffer.prefix(size)))
}

public func parentCallerName() -> String? {
    let parent = getppid()
    var name = [CChar](repeating: 0, count: 256)
    guard unsafe proc_name(parent, &name, 256) > 0 else { return nil }
    let procName = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return callerName(parentProcName: procName, argv: shellNames.contains(procName) ? readProcArgs(pid: parent) : nil)
}
