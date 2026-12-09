import Darwin
import Foundation

/// The calling process resolved from a Unix socket peer's ancestry.
public struct ClientProcess: Equatable, Sendable {
    /// Process names skipped while walking up from `slack-remote` to the calling agent or terminal.
    public static let skippedNames: Set<String> = [
        "slack-remote", "sh", "bash", "zsh", "fish", "dash", "env", "xargs", "timeout",
    ]

    public let pid: Int32
    public let name: String

    public init(pid: Int32, name: String) {
        self.pid = pid
        self.name = name
    }

    /// Walks up the process tree from `peerPID`, skipping shells and wrappers, and returns the first other process
    /// (or the last resolved ancestor after `maxDepth` parent steps).
    public static func resolve(
        peerPID: Int32,
        maxDepth: Int = 6,
        parentOf: (Int32) -> Int32? = systemParentPID,
        nameOf: (Int32) -> String? = systemProcessName
    ) -> ClientProcess? {
        guard peerPID > 0 else { return nil }
        let depth = max(0, maxDepth)
        var current = peerPID
        var visited: Set<Int32> = []
        var fallback: ClientProcess?

        for step in 0...depth {
            guard current > 0, visited.insert(current).inserted else { break }
            if let name = nameOf(current), !name.isEmpty {
                let process = ClientProcess(pid: current, name: name)
                if !skippedNames.contains(name) {
                    return process
                }
                fallback = process
            }
            guard step < depth, let parent = parentOf(current), parent > 0, parent != current else {
                break
            }
            current = parent
        }
        return fallback
    }

    /// Reads the parent PID for `pid` using `proc_pidinfo(PROC_PIDTBSDINFO)`.
    public static func systemParentPID(for pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let written = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard written == size, info.pbi_ppid > 0 else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    /// Reads the process name for `pid` using `proc_name`.
    public static func systemProcessName(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}
