import Darwin
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Records every CLI call handled by SlackRemote.app in a private local SQLite database.
public actor ActivityLog {
    public static var defaultURL: URL {
        SupportDirectory.url.appendingPathComponent("activity.sqlite")
    }

    /// Posted on the main actor after entries are inserted, pruned, or cleared.
    public static let didChangeNotification = Notification.Name("SlackRemoteActivityLogDidChange")

    public enum Failure: Error, LocalizedError, Equatable {
        case invalidPermissions
        case unsupportedVersion(Int32)
        case sqlite(code: Int32, message: String)

        public var errorDescription: String? {
            switch self {
            case .invalidPermissions:
                return "SlackRemote could not open the activity log because its file permissions or ownership are invalid."
            case .unsupportedVersion(let version):
                return "SlackRemote cannot read activity log schema version \(version)."
            case .sqlite(_, let message):
                return "Activity log database error: \(message)"
            }
        }
    }

    /// One recorded CLI call, matching the `activity` table columns.
    public struct Entry: Sendable, Identifiable, Equatable {
        public let id: Int64
        public let startedAt: Date
        public let durationMs: Int
        public let clientName: String?
        public let clientPID: Int32?
        public let command: String
        public let kind: ActivityDescription.Kind
        public let teamID: TeamID?
        public let teamName: String?
        public let userID: UserID?
        public let userName: String?
        public let conversationID: ConversationID?
        public let conversationName: String?
        public let summary: String
        public let approval: ApprovalDecision?
        public let status: Int32
        public let errorCode: String?
        public let requestJSON: String
        public let resultJSON: String?

        public init(
            id: Int64 = 0,
            startedAt: Date,
            durationMs: Int,
            clientName: String? = nil,
            clientPID: Int32? = nil,
            command: String,
            kind: ActivityDescription.Kind,
            teamID: TeamID? = nil,
            teamName: String? = nil,
            userID: UserID? = nil,
            userName: String? = nil,
            conversationID: ConversationID? = nil,
            conversationName: String? = nil,
            summary: String,
            approval: ApprovalDecision? = nil,
            status: Int32,
            errorCode: String? = nil,
            requestJSON: String,
            resultJSON: String? = nil
        ) {
            self.id = id
            self.startedAt = startedAt
            self.durationMs = durationMs
            self.clientName = clientName
            self.clientPID = clientPID
            self.command = command
            self.kind = kind
            self.teamID = teamID
            self.teamName = teamName
            self.userID = userID
            self.userName = userName
            self.conversationID = conversationID
            self.conversationName = conversationName
            self.summary = summary
            self.approval = approval
            self.status = status
            self.errorCode = errorCode
            self.requestJSON = requestJSON
            self.resultJSON = resultJSON
        }

        /// A desktop Slack link using the workspace and conversation recorded for this call.
        public var slackURL: URL? {
            guard let teamID, let conversationID else { return nil }

            // slack://channel opens channels and DMs by ID. The desktop client takes the exact
            // timestamp in `message` and the parent in `thread_ts`, which can also open a thread on its own.
            var components = URLComponents()
            components.scheme = "slack"
            components.host = "channel"
            var query = [URLQueryItem(name: "team", value: teamID.rawValue),
                         URLQueryItem(name: "id", value: conversationID.rawValue)]
            if let location = slackMessageLocation {
                if let message = location.message {
                    query.append(URLQueryItem(name: "message", value: message))
                }
                if let thread = location.thread {
                    query.append(URLQueryItem(name: "thread_ts", value: thread))
                }
            }
            components.queryItems = query
            return components.url
        }

        private var slackMessageLocation: (message: String?, thread: String?)? {
            let decoder = JSONDecoder()
            switch command {
            case "read":
                guard case .read(let request)? = try? decoder.decode(Operation.self, from: Data(requestJSON.utf8)),
                      let thread = request.thread, SlackTimestamp.isValid(thread) else { return nil }
                return (nil, thread)
            case "send", "reply", "react", "upload":
                guard status == 0, let resultJSON,
                      let receipt = try? decoder.decode(WriteLocation.self, from: Data(resultJSON.utf8)),
                      receipt.dryRun != true,
                      receipt.ts.map(SlackTimestamp.isValid) ?? (command == "upload"),
                      receipt.thread.map(SlackTimestamp.isValid) ?? (command != "reply") else { return nil }
                return (receipt.ts, receipt.thread)
            default:
                return nil
            }
        }

        /// WriteResult encodes the receipt or preview directly at the top level.
        private struct WriteLocation: Decodable {
            let ts: String?
            let thread: String?
            let dryRun: Bool?
        }
    }

    /// Filters and cursor paging options for reading entries newest first.
    public struct Query: Sendable, Equatable {
        public var team: TeamID?
        public var kind: ActivityDescription.Kind?
        public var text: String?
        public var before: Int64?
        public var limit: Int

        public init(
            team: TeamID? = nil,
            kind: ActivityDescription.Kind? = nil,
            text: String? = nil,
            before: Int64? = nil,
            limit: Int = 200
        ) {
            self.team = team
            self.kind = kind
            self.text = text
            self.before = before
            self.limit = limit
        }
    }

    private enum BoundValue {
        case text(String)
        case int64(Int64)
        case double(Double)
    }

    private let url: URL
    private let db: OpaquePointer

    public init(url: URL = defaultURL) throws {
        try Self.preparePrivateDatabaseFiles(at: url)

        // Resolve symlinked ancestor directories (such as /var -> /private/var) using POSIX realpath without
        // resolving the file itself, so SQLITE_OPEN_NOFOLLOW still rejects a symlinked database file.
        let openURL = try Self.canonicalParentDirectory(of: url).appendingPathComponent(url.lastPathComponent)
        self.url = openURL

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(openURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let handle { sqlite3_close_v2(handle) }
            throw Failure.sqlite(code: result, message: message)
        }

        do {
            sqlite3_busy_timeout(handle, 5_000)
            try Self.exec("PRAGMA journal_mode = WAL;", on: handle)
            try Self.exec("PRAGMA synchronous = NORMAL;", on: handle)
            try Self.exec("PRAGMA secure_delete = ON;", on: handle)
            try Self.migrate(on: handle)
            Self.enforceSidecarPermissions(for: openURL)
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }

        self.db = handle
    }

    deinit {
        sqlite3_close_v2(db)
    }

    /// Appends one completed command entry to the log.
    public func record(_ entry: Entry) throws {
        let sql = """
            INSERT INTO activity (
                started_at, duration_ms, client_name, client_pid, command, kind,
                team_id, team_name, user_id, user_name, conversation_id, conversation_name,
                summary, approval, status, error_code, request_json, result_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        try bindDouble(entry.startedAt.timeIntervalSince1970, at: 1, in: statement)
        try bindInt64(Int64(entry.durationMs), at: 2, in: statement)
        try bindOptionalText(entry.clientName, at: 3, in: statement)
        try bindOptionalInt32(entry.clientPID, at: 4, in: statement)
        try bindText(entry.command, at: 5, in: statement)
        try bindText(entry.kind.rawValue, at: 6, in: statement)
        try bindOptionalText(entry.teamID?.rawValue, at: 7, in: statement)
        try bindOptionalText(entry.teamName, at: 8, in: statement)
        try bindOptionalText(entry.userID?.rawValue, at: 9, in: statement)
        try bindOptionalText(entry.userName, at: 10, in: statement)
        try bindOptionalText(entry.conversationID?.rawValue, at: 11, in: statement)
        try bindOptionalText(entry.conversationName, at: 12, in: statement)
        try bindText(entry.summary, at: 13, in: statement)
        try bindOptionalText(entry.approval?.rawValue, at: 14, in: statement)
        try bindInt64(Int64(entry.status), at: 15, in: statement)
        try bindOptionalText(entry.errorCode, at: 16, in: statement)
        try bindText(entry.requestJSON, at: 17, in: statement)
        try bindOptionalText(entry.resultJSON, at: 18, in: statement)

        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE else {
            throw sqliteError(code: step)
        }
        Self.enforceSidecarPermissions(for: url)
        notifyDidChange()
    }

    /// Reads matching entries ordered newest first, paged by `query.before`.
    public func entries(_ query: Query = Query()) throws -> [Entry] {
        var clauses: [String] = []
        var bindings: [BoundValue] = []

        if let team = query.team {
            clauses.append("team_id = ?")
            bindings.append(.text(team.rawValue))
        }
        if let kind = query.kind {
            clauses.append("kind = ?")
            bindings.append(.text(kind.rawValue))
        }
        if let before = query.before {
            clauses.append("id < ?")
            bindings.append(.int64(before))
        }
        if let rawText = query.text, !rawText.isEmpty {
            let escaped = rawText
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let pattern = "%\(escaped)%"
            clauses.append(
                #"(summary LIKE ? ESCAPE '\' OR conversation_name LIKE ? ESCAPE '\' OR client_name LIKE ? ESCAPE '\' OR request_json LIKE ? ESCAPE '\')"#
            )
            for _ in 0..<4 {
                bindings.append(.text(pattern))
            }
        }

        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT id, started_at, duration_ms, client_name, client_pid, command, kind,
                   team_id, team_name, user_id, user_name, conversation_id, conversation_name,
                   summary, approval, status, error_code, request_json, result_json
            FROM activity
            \(whereClause)
            ORDER BY id DESC
            LIMIT ?;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        var index: Int32 = 1
        for value in bindings {
            switch value {
            case .text(let text):
                try bindText(text, at: index, in: statement)
            case .int64(let number):
                try bindInt64(number, at: index, in: statement)
            case .double(let number):
                try bindDouble(number, at: index, in: statement)
            }
            index += 1
        }
        try bindInt64(Int64(max(0, query.limit)), at: index, in: statement)

        var rows: [Entry] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                rows.append(readEntry(from: statement))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw sqliteError(code: step)
            }
        }
        return rows
    }

    /// Returns distinct workspaces recorded in the log, including removed accounts, sorted by display name.
    public func teams() throws -> [(id: TeamID, name: String)] {
        let sql = """
            SELECT team_id, COALESCE(
                (SELECT a2.team_name FROM activity a2
                 WHERE a2.team_id = a1.team_id AND a2.team_name IS NOT NULL AND a2.team_name != ''
                 ORDER BY a2.id DESC LIMIT 1),
                team_id
            ) AS name
            FROM activity a1
            WHERE team_id IS NOT NULL
            GROUP BY team_id
            ORDER BY LOWER(name) ASC, team_id ASC;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }

        var results: [(id: TeamID, name: String)] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                guard let rawID = columnText(0, in: statement),
                      let teamID = TeamID(rawID) else { continue }
                let name = columnText(1, in: statement) ?? rawID
                results.append((id: teamID, name: name))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw sqliteError(code: step)
            }
        }
        return results
    }

    /// Deletes entries whose `started_at` timestamp is earlier than `cutoff`.
    public func prune(olderThan cutoff: Date) throws {
        let statement = try prepare("DELETE FROM activity WHERE started_at < ?;")
        defer { sqlite3_finalize(statement) }

        try bindDouble(cutoff.timeIntervalSince1970, at: 1, in: statement)
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE else {
            throw sqliteError(code: step)
        }
        if sqlite3_changes(db) > 0 {
            notifyDidChange()
        }
    }

    /// Deletes every entry and leaves no copy in the WAL or free pages.
    public func clear() throws {
        try Self.exec("DELETE FROM activity;", on: db)
        try Self.exec("VACUUM;", on: db)
        try Self.exec("PRAGMA wal_checkpoint(TRUNCATE);", on: db)
        Self.enforceSidecarPermissions(for: url)
        notifyDidChange()
    }

    private func notifyDidChange() {
        let url = self.url
        Task { @MainActor in
            NotificationCenter.default.post(name: ActivityLog.didChangeNotification, object: url)
        }
    }

    // MARK: - Schema & file security

    private static func canonicalParentDirectory(of url: URL) throws -> URL {
        let directory = url.deletingLastPathComponent()
        guard let resolved = Darwin.realpath(directory.path, nil) else {
            throw Failure.invalidPermissions
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    private static func preparePrivateDatabaseFiles(at url: URL) throws {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw Failure.invalidPermissions
        }

        let dirFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { throw Failure.invalidPermissions }
        defer { close(dirFD) }
        var dirInfo = stat()
        guard fstat(dirFD, &dirInfo) == 0, dirInfo.st_uid == geteuid(), fchmod(dirFD, 0o700) == 0 else {
            throw Failure.invalidPermissions
        }

        let createdFD = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if createdFD >= 0 {
            defer { close(createdFD) }
            guard fchmod(createdFD, 0o600) == 0 else { throw Failure.invalidPermissions }
        } else if errno == EEXIST {
            let existingFD = Darwin.open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard existingFD >= 0 else { throw Failure.invalidPermissions }
            defer { close(existingFD) }
            var info = stat()
            guard fstat(existingFD, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(),
                  info.st_mode & 0o777 == 0o600 else {
                throw Failure.invalidPermissions
            }
        } else {
            throw Failure.invalidPermissions
        }

        // Reject symlinked, foreign-owned, or group/world-accessible sidecars before SQLite touches them.
        for suffix in ["-wal", "-shm"] {
            let path = url.path + suffix
            let fd = Darwin.open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                if errno == ENOENT { continue }
                throw Failure.invalidPermissions
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(),
                  info.st_mode & 0o077 == 0,
                  fchmod(fd, 0o600) == 0 else {
                throw Failure.invalidPermissions
            }
        }
    }

    private static func enforceSidecarPermissions(for url: URL) {
        for suffix in ["-wal", "-shm"] {
            let path = url.path + suffix
            let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var info = stat()
            if fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
               info.st_mode & 0o777 != 0o600 {
                _ = fchmod(fd, 0o600)
            }
        }
    }

    private static func migrate(on db: OpaquePointer) throws {
        let version = try readUserVersion(on: db)
        if version == 0 {
            try exec("BEGIN IMMEDIATE;", on: db)
            do {
                try exec(
                    """
                    CREATE TABLE activity (
                        id INTEGER PRIMARY KEY,
                        started_at REAL NOT NULL,
                        duration_ms INTEGER NOT NULL,
                        client_name TEXT,
                        client_pid INTEGER,
                        command TEXT NOT NULL,
                        kind TEXT NOT NULL CHECK (kind IN ('read', 'write', 'account', 'system')),
                        team_id TEXT,
                        team_name TEXT,
                        user_id TEXT,
                        user_name TEXT,
                        conversation_id TEXT,
                        conversation_name TEXT,
                        summary TEXT NOT NULL,
                        approval TEXT CHECK (approval IN ('approved', 'denied', 'timeout', 'cancelled')),
                        status INTEGER NOT NULL,
                        error_code TEXT,
                        request_json TEXT NOT NULL,
                        result_json TEXT
                    );
                    CREATE INDEX activity_started_at ON activity (started_at);
                    CREATE INDEX activity_team_started_at ON activity (team_id, started_at);
                    PRAGMA user_version = 1;
                    """,
                    on: db
                )
                try exec("COMMIT;", on: db)
            } catch {
                _ = try? exec("ROLLBACK;", on: db)
                throw error
            }
        } else if version > 1 {
            throw Failure.unsupportedVersion(version)
        }
    }

    private static func readUserVersion(on db: OpaquePointer) throws -> Int32 {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            throw sqliteError(code: result, on: db)
        }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW else {
            throw sqliteError(code: step, on: db)
        }
        return sqlite3_column_int(statement, 0)
    }

    private static func exec(_ sql: String, on db: OpaquePointer) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else {
            throw sqliteError(code: result, on: db)
        }
    }

    private static func sqliteError(code: Int32, on db: OpaquePointer) -> Failure {
        let message = String(cString: sqlite3_errmsg(db))
        return .sqlite(code: code, message: message)
    }

    // MARK: - Prepared statement helpers

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            throw sqliteError(code: result)
        }
        return statement
    }

    private func sqliteError(code: Int32) -> Failure {
        Self.sqliteError(code: code, on: db)
    }

    private func bindText(_ value: String, at index: Int32, in statement: OpaquePointer) throws {
        let result = value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        }
        guard result == SQLITE_OK else { throw sqliteError(code: result) }
    }

    private func bindOptionalText(_ value: String?, at index: Int32, in statement: OpaquePointer) throws {
        if let value {
            try bindText(value, at: index, in: statement)
        } else {
            let result = sqlite3_bind_null(statement, index)
            guard result == SQLITE_OK else { throw sqliteError(code: result) }
        }
    }

    private func bindInt64(_ value: Int64, at index: Int32, in statement: OpaquePointer) throws {
        let result = sqlite3_bind_int64(statement, index, value)
        guard result == SQLITE_OK else { throw sqliteError(code: result) }
    }

    private func bindOptionalInt32(_ value: Int32?, at index: Int32, in statement: OpaquePointer) throws {
        let result: Int32
        if let value {
            result = sqlite3_bind_int(statement, index, value)
        } else {
            result = sqlite3_bind_null(statement, index)
        }
        guard result == SQLITE_OK else { throw sqliteError(code: result) }
    }

    private func bindDouble(_ value: Double, at index: Int32, in statement: OpaquePointer) throws {
        let result = sqlite3_bind_double(statement, index, value)
        guard result == SQLITE_OK else { throw sqliteError(code: result) }
    }

    private func columnText(_ index: Int32, in statement: OpaquePointer) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    private func columnOptionalInt32(_ index: Int32, in statement: OpaquePointer) -> Int32? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int(statement, index)
    }

    private func readEntry(from statement: OpaquePointer) -> Entry {
        let id = sqlite3_column_int64(statement, 0)
        let startedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
        let durationMs = Int(sqlite3_column_int64(statement, 2))
        let clientName = columnText(3, in: statement)
        let clientPID = columnOptionalInt32(4, in: statement)
        let command = columnText(5, in: statement) ?? ""
        let kind = columnText(6, in: statement).flatMap(ActivityDescription.Kind.init(rawValue:)) ?? .system
        let teamID = columnText(7, in: statement).flatMap(TeamID.init(rawValue:))
        let teamName = columnText(8, in: statement)
        let userID = columnText(9, in: statement).flatMap(UserID.init(rawValue:))
        let userName = columnText(10, in: statement)
        let conversationID = columnText(11, in: statement).flatMap(ConversationID.init(rawValue:))
        let conversationName = columnText(12, in: statement)
        let summary = columnText(13, in: statement) ?? ""
        let approval = columnText(14, in: statement).flatMap(ApprovalDecision.init(rawValue:))
        let status = sqlite3_column_int(statement, 15)
        let errorCode = columnText(16, in: statement)
        let requestJSON = columnText(17, in: statement) ?? ""
        let resultJSON = columnText(18, in: statement)

        return Entry(
            id: id,
            startedAt: startedAt,
            durationMs: durationMs,
            clientName: clientName,
            clientPID: clientPID,
            command: command,
            kind: kind,
            teamID: teamID,
            teamName: teamName,
            userID: userID,
            userName: userName,
            conversationID: conversationID,
            conversationName: conversationName,
            summary: summary,
            approval: approval,
            status: status,
            errorCode: errorCode,
            requestJSON: requestJSON,
            resultJSON: resultJSON
        )
    }
}
