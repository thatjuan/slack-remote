import Darwin
import Foundation

/// Reads and atomically replaces private user-owned files without following symlinks.
enum PrivateFile {
    enum Failure: Error {
        case unreadable
        case writeFailed
    }

    enum Permissions {
        /// Exact mode 0600 (owner read/write only).
        case ownerReadWrite
        /// No group or other permission bits (`mode & 0o077 == 0`).
        case noGroupOrOther
    }

    /// Returns `nil` when the file does not exist, or throws `Failure.unreadable` on symlink, ownership, or mode issues.
    static func read(from url: URL, permissions: Permissions = .ownerReadWrite) throws -> Data? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.unreadable
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            throw Failure.unreadable
        }
        switch permissions {
        case .ownerReadWrite:
            guard info.st_mode & 0o777 == 0o600 else { throw Failure.unreadable }
        case .noGroupOrOther:
            guard info.st_mode & 0o077 == 0 else { throw Failure.unreadable }
        }
        do {
            return try file.readToEnd() ?? Data()
        } catch {
            throw Failure.unreadable
        }
    }

    /// Stages a private `0600` temporary file in the same directory and atomically renames it into place.
    static func write(_ data: Data, to url: URL, tempPrefix: String, enforceDirectoryMode: Bool = true) throws {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.writeFailed
        }
        if enforceDirectoryMode {
            let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directoryFD >= 0 else { throw Failure.writeFailed }
            defer { close(directoryFD) }
            var info = stat()
            guard fstat(directoryFD, &info) == 0, info.st_uid == geteuid(),
                  fchmod(directoryFD, 0o700) == 0 else {
                throw Failure.writeFailed
            }
        }

        var path = Array(directory.appendingPathComponent(".\(tempPrefix).XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&path)
        guard descriptor >= 0 else { throw Failure.writeFailed }
        let temporary = String(cString: path)
        defer { unlink(temporary) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        guard fchmod(descriptor, 0o600) == 0 else { throw Failure.writeFailed }
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            throw Failure.writeFailed
        }
        guard rename(temporary, url.path) == 0 else { throw Failure.writeFailed }
    }
}
