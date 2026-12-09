import Foundation

/// User settings owned by SlackRemote.app. Only the app's UI changes them.
public struct AppSettings: Codable, Equatable, Sendable {
    public static var fileURL: URL {
        SupportDirectory.url.appendingPathComponent("settings.json")
    }

    public var version = 1
    public var access = AccessPolicy()
    public var safeMode = false
    /// How long a write waits for a decision before it is denied.
    public var approvalTimeout: Double = 300
    // The activity log issue adds its fields here, with defaults,
    // so older files keep decoding.

    public init(version: Int = 1, access: AccessPolicy = AccessPolicy(),
                safeMode: Bool = false, approvalTimeout: Double = 300) {
        self.version = version
        self.access = access
        self.safeMode = safeMode
        self.approvalTimeout = approvalTimeout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        access = try container.decodeIfPresent(AccessPolicy.self, forKey: .access) ?? AccessPolicy()
        safeMode = try container.decodeIfPresent(Bool.self, forKey: .safeMode) ?? false
        approvalTimeout = try container.decodeIfPresent(Double.self, forKey: .approvalTimeout) ?? 300
    }

    /// Loads private settings from disk; a missing file returns defaults, while an unreadable or invalid file fails closed.
    public static func load(from url: URL = fileURL) throws -> AppSettings {
        let data: Data?
        do {
            data = try PrivateFile.read(from: url, permissions: .ownerReadWrite)
        } catch {
            throw RemoteError.configInvalid
        }
        guard let data else { return AppSettings() }
        do {
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            try settings.validate()
            return settings
        } catch {
            throw RemoteError.configInvalid
        }
    }

    /// Atomically saves private settings after verifying any existing file at `url` is readable and valid.
    public func save(to url: URL = fileURL) throws {
        try validate()
        _ = try Self.load(from: url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let payload = try encoder.encode(self) + Data([0x0a])
            try PrivateFile.write(payload, to: url, tempPrefix: "settings", enforceDirectoryMode: true)
        } catch {
            throw RemoteError.configInvalid
        }
    }

    private func validate() throws {
        guard version == 1, approvalTimeout.isFinite, approvalTimeout > 0 else { throw RemoteError.configInvalid }
    }
}

/// Workspace and per-conversation access rules enforced by SlackRemote.app on every CLI call.
public struct AccessPolicy: Codable, Equatable, Sendable {
    public enum WorkspaceAccess: String, Codable, Equatable, Sendable {
        case full
        case readOnly = "read_only"
        case locked
    }

    public enum ConversationAccess: String, Codable, Equatable, Sendable {
        case readOnly = "read_only"
        case blocked
    }

    public struct ConversationRule: Codable, Equatable, Sendable {
        public var access: ConversationAccess
        /// Display name captured when the rule was added, for the Settings window only.
        public var name: String?

        public init(access: ConversationAccess, name: String? = nil) {
            self.access = access
            self.name = name
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            access = try container.decode(ConversationAccess.self, forKey: .access)
            name = try container.decodeIfPresent(String.self, forKey: .name)
        }
    }

    public struct Workspace: Codable, Equatable, Sendable {
        public var access: WorkspaceAccess = .full
        public var conversations: [ConversationID: ConversationRule] = [:]

        public init(access: WorkspaceAccess = .full, conversations: [ConversationID: ConversationRule] = [:]) {
            self.access = access
            self.conversations = conversations
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            access = try container.decodeIfPresent(WorkspaceAccess.self, forKey: .access) ?? .full
            conversations = try container.decodeIfPresent([ConversationID: ConversationRule].self,
                                                          forKey: .conversations) ?? [:]
        }
    }

    public var workspaces: [TeamID: Workspace] = [:]

    public enum Action: Sendable { case read, write }

    public init(workspaces: [TeamID: Workspace] = [:]) {
        self.workspaces = workspaces
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspaces = try container.decodeIfPresent([TeamID: Workspace].self, forKey: .workspaces) ?? [:]
    }

    /// Throws `RemoteError.policyDenied` when the rule for this team or conversation forbids the action.
    public func check(_ action: Action, team: TeamID, conversation: ConversationID? = nil) throws {
        let workspace = workspaces[team]
        let workspaceAccess = workspace?.access ?? .full
        if workspaceAccess == .locked {
            throw RemoteError.policyDenied(reason: .workspaceLocked, team: team, conversation: nil)
        }
        let conversationAccess = conversation.flatMap { workspace?.conversations[$0]?.access }
        if conversationAccess == .blocked, let conversation {
            throw RemoteError.policyDenied(reason: .conversationBlocked, team: team, conversation: conversation)
        }
        guard action == .write else { return }
        if workspaceAccess == .readOnly {
            throw RemoteError.policyDenied(reason: .workspaceReadOnly, team: team, conversation: nil)
        }
        if conversationAccess == .readOnly, let conversation {
            throw RemoteError.policyDenied(reason: .conversationReadOnly, team: team, conversation: conversation)
        }
    }

    public func isLocked(_ team: TeamID) -> Bool {
        workspaces[team]?.access == .locked
    }

    public func isBlocked(_ conversation: ConversationID, in team: TeamID) -> Bool {
        isLocked(team) || workspaces[team]?.conversations[conversation]?.access == .blocked
    }

    /// Whether writes are forbidden for a non-blocked conversation in this workspace.
    public func isReadOnly(_ conversation: ConversationID, in team: TeamID) -> Bool {
        let workspace = workspaces[team]
        return workspace?.access == .readOnly || workspace?.conversations[conversation]?.access == .readOnly
    }

    /// Returns all explicitly blocked conversation IDs configured in `team`.
    public func blockedConversations(in team: TeamID) -> [ConversationID] {
        guard let workspace = workspaces[team] else { return [] }
        return workspace.conversations.compactMap { $0.value.access == .blocked ? $0.key : nil }
    }

    /// Returns accounts with locked workspaces removed, dropping accounts left with no visible workspaces.
    public func visibleAccounts(in accounts: [AccountRecord]) -> [AccountRecord] {
        accounts.compactMap { account in
            let visible = account.teams.filter { !isLocked($0.id) }
            guard !visible.isEmpty else { return nil }
            var copy = account
            copy.teams = visible
            return copy
        }
    }

    /// Throws `policyDenied(.workspaceLocked, ...)` if removing `account` would affect any locked workspace.
    public func checkRemoval(of account: AccountRecord) throws {
        if let locked = account.teams.first(where: { isLocked($0.id) }) {
            throw RemoteError.policyDenied(reason: .workspaceLocked, team: locked.id, conversation: nil)
        }
    }
}
