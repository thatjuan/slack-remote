import Foundation

/// The outcome of one sync pass, or the current on/off/unavailable state when no pass ran.
public struct SyncReport: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case on, off, unavailable
    }

    public struct Account: Sendable, Equatable {
        public var id: AccountID
        public var teams: [TeamID]

        public init(id: AccountID, teams: [TeamID]) {
            self.id = id
            self.teams = teams
        }
    }

    public struct Conflict: Sendable, Equatable {
        public var team: TeamID
        public var reason: String

        public init(team: TeamID, reason: String) {
            self.team = team
            self.reason = reason
        }
    }

    public static let offDetail = "sync is off in the SlackRemote menu"
    public static let noEntitlementDetail = "this build of SlackRemote.app cannot use iCloud Keychain"
    public static let keychainUnavailableDetail = "iCloud Keychain is unavailable"

    public var status: Status
    public var detail: String?
    public var imported: [Account]
    public var updated: [Account]
    public var removed: [Account]
    public var exported: [Account]
    public var conflicts: [Conflict]
    /// Local accounts whose keychain version this Mac has recorded.
    public var syncedAccountIDs: [AccountID]

    public init(status: Status, detail: String? = nil, imported: [Account] = [], updated: [Account] = [],
                removed: [Account] = [], exported: [Account] = [], conflicts: [Conflict] = [],
                syncedAccountIDs: [AccountID] = []) {
        self.status = status
        self.detail = detail
        self.imported = imported
        self.updated = updated
        self.removed = removed
        self.exported = exported
        self.conflicts = conflicts
        self.syncedAccountIDs = syncedAccountIDs
    }

    public static func unavailable(_ detail: String) -> SyncReport {
        SyncReport(status: .unavailable, detail: detail)
    }
}
