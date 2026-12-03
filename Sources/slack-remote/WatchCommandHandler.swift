import Darwin
import Foundation
import os
import SlackRemoteCore

struct WatchCommandInput {
    let line: Data
    let environment: [String: String]

    init(line: Data) throws {
        struct Fields: Decodable {
            let type, team, conversation, ts, threadTs, user: String?
        }
        let fields = try JSONDecoder().decode(Fields.self, from: line)
        self.line = line
        environment = [
            "SLACK_REMOTE_EVENT_TYPE": fields.type ?? "",
            "SLACK_REMOTE_TEAM": fields.team ?? "",
            "SLACK_REMOTE_CONVERSATION": fields.conversation ?? "",
            "SLACK_REMOTE_TS": fields.ts ?? "",
            "SLACK_REMOTE_THREAD_TS": fields.threadTs ?? "",
            "SLACK_REMOTE_USER": fields.user ?? "",
        ]
    }
}

/// Runs one handler per stdout frame. The caller waits before reading the next frame.
final class WatchCommandHandler: Sendable {
    private struct Execution: Sendable {
        let pid: pid_t
        let finished = DispatchSemaphore(value: 0)
        let exitCode = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    }

    private struct State {
        var active: Execution?
        var interrupted = false
    }

    private let command: String
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ command: String) {
        self.command = command
    }

    func interrupt(_ signal: Int32) {
        state.withLock { state in
            state.interrupted = true
            if let active = state.active {
                kill(-active.pid, signal)
                active.finished.signal()
            }
        }
    }

    func run(_ line: Data) throws {
        let input = try WatchCommandInput(line: line)
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw RemoteError.internalError(operation: "watch_exec_pipe")
        }

        let active = try state.withLock { state in
            guard !state.interrupted else { throw RemoteError.interrupted }
            let child = try spawn(input, stdin: reader.fileDescriptor, writer: writer.fileDescriptor)
            let active = Execution(pid: child)
            state.active = active
            return active
        }
        try? reader.close()
        // Interrupt the watch even if the shell traps SIGINT or stops reading stdin.
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: input.line)
            try? writer.close()
            self.finish(active)
        }
        active.finished.wait()
        if state.withLock({ $0.interrupted }) { throw RemoteError.interrupted }
        guard let code = active.exitCode.withLock({ $0 }) else {
            throw RemoteError.internalError(operation: "watch_exec_wait")
        }
        if code != 0 {
            let ts = input.environment["SLACK_REMOTE_TS"] ?? ""
            let warning = "slack-remote: --exec exited \(code) for ts \(ts)\n"
            try FileHandle.standardError.write(contentsOf: Data(warning.utf8))
        }
    }

    private func finish(_ active: Execution) {
        var info = siginfo_t()
        var waited: Int32
        // Keep the child PID reserved until the signal handler can no longer target it.
        repeat { waited = waitid(P_PID, id_t(active.pid), &info, WEXITED | WNOWAIT) } while waited == -1 && errno == EINTR
        state.withLock { $0.active = nil }
        if waited == 0 {
            while waitpid(active.pid, nil, 0) == -1, errno == EINTR {}
            let code = info.si_code == CLD_EXITED ? info.si_status : 128 + info.si_status
            active.exitCode.withLock { $0 = code }
        }
        active.finished.signal()
    }

    private func spawn(_ input: WatchCommandInput, stdin: Int32, writer: Int32) throws -> pid_t {
        func check(_ result: Int32) throws {
            guard result == 0 else { throw RemoteError.internalError(operation: "watch_exec_spawn") }
        }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        // Close the child's copy of the write end so stdin sees EOF after this line.
        try check(posix_spawn_file_actions_addclose(&actions, writer))
        try check(posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO))
        if stdin != STDIN_FILENO { try check(posix_spawn_file_actions_addclose(&actions, stdin)) }

        // Isolate the shell and its descendants, and undo the CLI's ignored signals in the child.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        [SIGINT, SIGTERM, SIGHUP].forEach { sigaddset(&defaults, $0) }
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)))

        let shell = "/bin/sh"
        let environment = ProcessInfo.processInfo.environment.merging(input.environment) { _, value in value }
        var args = [shell, "-c", command].map { strdup($0) }
        var env = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { args.forEach { free($0) }; env.forEach { free($0) } }
        args.append(nil)
        env.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, shell, &actions, &attributes, &args, &env))
        return child
    }
}
