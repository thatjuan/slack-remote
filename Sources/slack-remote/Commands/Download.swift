import ArgumentParser
import Darwin
import Foundation
import os
import SlackRemoteCore

/// Downloads one Slack file through the helper into an atomically placed local file.
struct Download: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Download a Slack file attachment to a local path.")

    @OptionGroup var options: CommandOptions
    @OptionGroup var workspace: WorkspaceOptions
    @Option(help: "Slack file ID.") var file: String
    @Option(help: "Destination file path.") var out: String
    @Flag(help: "Replace the destination if it already exists.") var force = false
    @Option(help: "Maximum file size in bytes, up to 1,000,000,000.") var maxSize = UploadRequest.defaultMaxSize

    func validate() throws {
        guard (1...UploadRequest.maximumMaxSize).contains(maxSize) else {
            throw ValidationError("--max-size must be between 1 and 1,000,000,000 bytes.")
        }
    }

    func run() throws {
        guard DownloadRequest.isValidFileID(file) else {
            try fail(.fileRejected(reason: "invalid_id"))
        }

        let resolvedPath: String
        let prepared: (descriptor: Int32, tempPath: String)
        do {
            resolvedPath = try DownloadDestination.resolvePath(out)
            prepared = try DownloadDestination.prepare(path: resolvedPath, force: force)
        } catch let error as RemoteError {
            try fail(error)
        }

        var committed = false
        defer {
            close(prepared.descriptor)
            if !committed {
                unlink(prepared.tempPath)
            }
        }

        let request = DownloadRequest(team: workspace.team, fileId: file, path: resolvedPath, maxSize: maxSize)
        var receipt = Data()
        let interrupted = OSAllocatedUnfairLock(initialState: false)
        let status = HelperClient.call(
            command: "download",
            operation: .download(request),
            timeout: options.timeout,
            file: prepared.descriptor,
            onStdout: { receipt.append($0) },
            onSignal: { _ in interrupted.withLock { $0 = true } }
        )

        if status != 0 {
            throw ExitCode(status)
        }
        if interrupted.withLock({ $0 }) {
            try fail(.interrupted)
        }

        do {
            try DownloadDestination.commit(descriptor: prepared.descriptor, tempPath: prepared.tempPath,
                                           destination: resolvedPath, force: force)
            committed = true
        } catch let error as RemoteError {
            try fail(error)
        }

        try FileHandle.standardOutput.write(contentsOf: receipt)
    }

    private func fail(_ error: RemoteError) throws -> Never {
        try Envelope.writeFailure("download", error: error)
        throw ExitCode(error.exitStatus)
    }
}

/// Manages local destination checks, temp-file creation and atomic placement for `download`.
enum DownloadDestination {
    /// Expands `~` and resolves relative paths against `currentDirectory` without following symlinks.
    static func resolvePath(_ raw: String,
                            currentDirectory: String = FileManager.default.currentDirectoryPath) throws -> String {
        guard !raw.isEmpty else { throw RemoteError.fileRejected(reason: "unwritable") }
        let expanded = (raw as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded)
        } else {
            url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: currentDirectory, isDirectory: true))
        }
        let resolved = url.standardized.path
        if expanded.hasSuffix("/"), resolved != "/" {
            var info = stat()
            if lstat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                throw RemoteError.fileRejected(reason: "is_directory")
            }
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        return resolved
    }

    /// Validates the destination path and opens an empty 0600 temp file in its parent directory.
    static func prepare(path: String, force: Bool) throws -> (descriptor: Int32, tempPath: String) {
        var info = stat()
        if lstat(path, &info) == 0 {
            if info.st_mode & S_IFMT == S_IFDIR {
                throw RemoteError.fileRejected(reason: "is_directory")
            }
            if !force {
                throw RemoteError.fileRejected(reason: "exists")
            }
        } else if errno != ENOENT {
            throw RemoteError.fileRejected(reason: "unwritable")
        }

        let parent = (path as NSString).deletingLastPathComponent
        var parentInfo = stat()
        guard stat(parent, &parentInfo) == 0, parentInfo.st_mode & S_IFMT == S_IFDIR,
              access(parent, W_OK | X_OK) == 0 else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }

        let templatePath = parent == "/" ? "/.slack-remote-download.XXXXXX" : "\(parent)/.slack-remote-download.XXXXXX"
        var template = Array(templatePath.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return (fd, String(cString: template))
    }

    /// Applies the process umask to the temp file and moves it into `destination`.
    static func commit(descriptor: Int32, tempPath: String, destination: String, force: Bool) throws {
        let mode = mode_t(0o666) & ~currentUmask()
        guard fchmod(descriptor, mode) == 0 else {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
        let moved: Int32
        if force {
            moved = rename(tempPath, destination)
        } else {
            moved = renamex_np(tempPath, destination, UInt32(RENAME_EXCL))
        }
        guard moved == 0 else {
            switch errno {
            case EEXIST: throw RemoteError.fileRejected(reason: "exists")
            case EISDIR: throw RemoteError.fileRejected(reason: "is_directory")
            default: throw RemoteError.fileRejected(reason: "unwritable")
            }
        }
    }

    private static func currentUmask() -> mode_t {
        let mask = umask(0)
        umask(mask)
        return mask
    }
}
