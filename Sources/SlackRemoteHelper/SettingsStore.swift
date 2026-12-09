import Foundation
import os
import SlackRemoteCore

/// Owns the app's settings on the main actor, persists every edit atomically, and shares live snapshots with operations.
@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: AppSettings
    private let fileURL: URL
    private let accessSnapshot: OSAllocatedUnfairLock<AccessPolicy>
    var onChange: (() -> Void)?

    init(settings: AppSettings, fileURL: URL = AppSettings.fileURL) {
        self.settings = settings
        self.fileURL = fileURL
        self.accessSnapshot = OSAllocatedUnfairLock(initialState: settings.access)
    }

    /// Thread-safe snapshot of the current access policy for synchronous operation checks.
    nonisolated var currentAccess: AccessPolicy {
        accessSnapshot.withLock { $0 }
    }

    var access: AccessPolicy { settings.access }

    func workspaceAccess(for team: TeamID) -> AccessPolicy.WorkspaceAccess {
        settings.access.workspaces[team]?.access ?? .full
    }

    /// Applies an edit, writes it atomically to disk, and publishes the updated state.
    func update(_ mutate: (inout AppSettings) -> Void) throws {
        var next = settings
        mutate(&next)
        guard next != settings else { return }
        try next.save(to: fileURL)
        let updatedAccess = next.access
        settings = next
        accessSnapshot.withLock { $0 = updatedAccess }
        onChange?()
    }

    func setWorkspaceAccess(_ access: AccessPolicy.WorkspaceAccess, for team: TeamID) throws {
        try update { settings in
            var workspace = settings.access.workspaces[team] ?? .init()
            workspace.access = access
            Self.store(workspace, for: team, in: &settings.access)
        }
    }

    func setConversationRule(_ rule: AccessPolicy.ConversationRule, for conversation: ConversationID,
                             in team: TeamID) throws {
        try update { settings in
            var workspace = settings.access.workspaces[team] ?? .init()
            workspace.conversations[conversation] = rule
            Self.store(workspace, for: team, in: &settings.access)
        }
    }

    func removeConversationRule(for conversation: ConversationID, in team: TeamID) throws {
        try update { settings in
            guard var workspace = settings.access.workspaces[team] else { return }
            workspace.conversations.removeValue(forKey: conversation)
            Self.store(workspace, for: team, in: &settings.access)
        }
    }

    func removeWorkspaces(_ teams: [TeamID]) throws {
        try update { settings in
            for team in teams {
                settings.access.workspaces.removeValue(forKey: team)
            }
        }
    }

    private static func store(_ workspace: AccessPolicy.Workspace, for team: TeamID, in policy: inout AccessPolicy) {
        if workspace.access == .full && workspace.conversations.isEmpty {
            policy.workspaces.removeValue(forKey: team)
        } else {
            policy.workspaces[team] = workspace
        }
    }
}
