import Foundation
import os
import SlackRemoteCore

/// Owns the app's settings on the main actor, persists every edit atomically, and shares live snapshots with operations.
@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: AppSettings
    private let fileURL: URL
    private let snapshot: OSAllocatedUnfairLock<AppSettings>
    var onChange: (() -> Void)?
    var onRetentionChange: ((Int?) -> Void)?

    init(settings: AppSettings, fileURL: URL = AppSettings.fileURL) {
        self.settings = settings
        self.fileURL = fileURL
        self.snapshot = OSAllocatedUnfairLock(initialState: settings)
    }

    /// Thread-safe snapshot of the current access policy for synchronous operation checks.
    nonisolated var currentAccess: AccessPolicy {
        snapshot.withLock { $0.access }
    }

    /// Thread-safe snapshot of the current safe mode settings for synchronous checks.
    nonisolated var currentSafeMode: SafeModeStatus {
        snapshot.withLock { SafeModeStatus(enabled: $0.safeMode, timeout: $0.approvalTimeout) }
    }

    /// Thread-safe snapshot of the current activity retention period in days (`nil` means keep forever).
    nonisolated var currentActivityRetentionDays: Int? {
        snapshot.withLock { $0.activityRetentionDays }
    }

    var access: AccessPolicy { settings.access }
    var safeMode: Bool { settings.safeMode }
    var approvalTimeout: Double { settings.approvalTimeout }
    var activityRetentionDays: Int? { settings.activityRetentionDays }

    func workspaceAccess(for team: TeamID) -> AccessPolicy.WorkspaceAccess {
        settings.access.workspaces[team]?.access ?? .full
    }

    /// Applies an edit, writes it atomically to disk, and publishes the updated state.
    func update(_ mutate: (inout AppSettings) -> Void) throws {
        let previous = settings
        var next = previous
        mutate(&next)
        guard next != previous else { return }
        try next.save(to: fileURL)
        let updated = next
        settings = updated
        snapshot.withLock { $0 = updated }
        onChange?()
        if updated.activityRetentionDays != previous.activityRetentionDays {
            onRetentionChange?(updated.activityRetentionDays)
        }
    }

    func setSafeMode(_ enabled: Bool) throws {
        try update { $0.safeMode = enabled }
    }

    func setApprovalTimeout(_ timeout: Double) throws {
        try update { $0.approvalTimeout = timeout }
    }

    func setActivityRetentionDays(_ days: Int?) throws {
        try update { $0.activityRetentionDays = days }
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
