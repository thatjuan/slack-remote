import Foundation

/// What one sync pass should do. Each account is mutated by at most one action.
/// `prune` deletes a tombstone older than 30 days and can accompany `removeLocal`.
/// A Mac kept offline for more than 30 days can bring a removed account back, because the tombstone is gone
/// and a missing item never deletes a local account.
public enum SyncAction: Equatable, Sendable {
    case export(AccountID)
    case importNew(SyncedAccount)
    case updateCookies(SyncedAccount)
    case removeLocal(AccountID)
    /// The same workspace is signed in under another account id, and the remote copy is newer.
    case replaceLocal(loser: AccountID, winner: SyncedAccount)
    /// The local account won an identity tie. The Mac that still has `AccountID` replaces it on its next pass.
    case tombstone(AccountID)
    case conflict(team: TeamID, reason: String)
    case prune(AccountID)
}

/// Pure merge of local accounts, this Mac's sync memory, and iCloud Keychain items.
public enum SyncPlanner {
    public static let tombstoneLifetime: TimeInterval = 30 * 24 * 60 * 60

    /// Decide the pass. `localCookieDigests` maps an account to the SHA-256 hex of its `d` cookie.
    public static func plan(local: [AccountRecord], state: SyncState, remote: [SyncedAccount],
                            localCookieDigests: [AccountID: String], now: Date) -> [SyncAction] {
        let remoteByID = newest(remote)
        var actions: [SyncAction] = []
        var mutated: Set<AccountID> = []

        let tombstones = remoteByID.values
            .filter { $0.removedAt != nil }
            .sorted { $0.account.rawValue.uuidString < $1.account.rawValue.uuidString }
        for item in tombstones {
            guard let removedAt = item.removedAt else { continue }
            let expired = now.timeIntervalSince(removedAt) > tombstoneLifetime
            if let record = local.first(where: { $0.id == item.account }) {
                let signedIn = record.signedInAt ?? record.addedAt
                if signedIn < removedAt, let winner = successor(of: record, in: remoteByID.values) {
                    // Another Mac kept a different copy of these workspaces. Import it before dropping ours,
                    // so a failed import leaves this Mac signed in.
                    actions.append(.replaceLocal(loser: record.id, winner: winner))
                    mutated.insert(record.id)
                    mutated.insert(winner.account)
                    if expired { actions.append(.prune(item.account)) }
                } else if signedIn < removedAt {
                    actions.append(.removeLocal(record.id))
                    mutated.insert(record.id)
                    if expired { actions.append(.prune(item.account)) }
                } else {
                    actions.append(.export(record.id))
                    mutated.insert(record.id)
                }
            } else if expired {
                actions.append(.prune(item.account))
            }
        }

        let live = remoteByID.values
            .filter { $0.removedAt == nil }
            .sorted { $0.account.rawValue.uuidString < $1.account.rawValue.uuidString }
        for item in live {
            guard let record = local.first(where: { $0.id == item.account }), !mutated.contains(record.id) else { continue }
            switch sameAccountAction(local: record, item: item, state: state, digests: localCookieDigests) {
            case .none:
                break
            case .some(let action):
                actions.append(action)
                mutated.insert(record.id)
            }
        }

        for item in live {
            let overlapping = local.filter { record in
                record.id != item.account && !mutated.contains(record.id) && sharesTeam(record, item)
            }.sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
            if overlapping.isEmpty {
                // Two Macs that signed in separately can both have live items for a workspace until they settle.
                // A third Mac imports only the item that will win, so it never holds the loser.
                let blocked = local.contains { $0.id != item.account && sharesTeam($0, item) }
                    || live.contains { $0.account != item.account && sharesTeam($0, item) && wins($0, over: item) }
                if !blocked, local.contains(where: { $0.id == item.account }) == false {
                    actions.append(.importNew(item))
                }
                continue
            }
            if overlapping.count > 1 {
                for record in overlapping {
                    if let team = record.teams.first(where: { team in item.teams.contains { $0.id == team.id } }) {
                        actions.append(.conflict(team: team.id, reason: "extra_workspaces"))
                    }
                    mutated.insert(record.id)
                }
                continue
            }
            let record = overlapping[0]
            let decision = identityActions(local: record, remote: item)
            actions.append(contentsOf: decision)
            mutated.insert(record.id)
        }

        for record in local.sorted(by: { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString })
            where !mutated.contains(record.id) && remoteByID[record.id] == nil {
            actions.append(.export(record.id))
        }
        return actions
    }

    private static func newest(_ remote: [SyncedAccount]) -> [AccountID: SyncedAccount] {
        var byID: [AccountID: SyncedAccount] = [:]
        for item in remote {
            if let existing = byID[item.account], existing.updatedAt > item.updatedAt { continue }
            byID[item.account] = item
        }
        return byID
    }

    private static func sharesTeam(_ record: AccountRecord, _ item: SyncedAccount) -> Bool {
        let teams = Set(item.teams.map(\.id))
        return record.teams.contains { teams.contains($0.id) }
    }

    private static func sharesTeam(_ lhs: SyncedAccount, _ rhs: SyncedAccount) -> Bool {
        let teams = Set(rhs.teams.map(\.id))
        return lhs.teams.contains { teams.contains($0.id) }
    }

    /// The live item that replaced a tombstoned local account: same user in every one of its workspaces.
    private static func successor(of record: AccountRecord,
                                  in remote: Dictionary<AccountID, SyncedAccount>.Values) -> SyncedAccount? {
        remote
            .filter { item in
                item.removedAt == nil && item.account != record.id && record.teams.allSatisfy { team in
                    item.teams.contains { $0.id == team.id && $0.user == team.user }
                }
            }
            .max { wins($1, over: $0) }
    }

    /// The same order `identityActions` uses: newer sign-in first, then the larger UUID string.
    private static func wins(_ lhs: SyncedAccount, over rhs: SyncedAccount) -> Bool {
        if lhs.signedInAt != rhs.signedInAt { return lhs.signedInAt > rhs.signedInAt }
        return lhs.account.rawValue.uuidString > rhs.account.rawValue.uuidString
    }

    private static func sameAccountAction(local: AccountRecord, item: SyncedAccount, state: SyncState,
                                          digests: [AccountID: String]) -> SyncAction? {
        let remoteNewer: Bool
        let digestDiffers: Bool
        if let entry = state.accounts[local.id] {
            remoteNewer = item.updatedAt > entry.itemUpdatedAt
            digestDiffers = (digests[local.id] ?? "") != entry.cookieDigest
        } else {
            remoteNewer = true
            digestDiffers = true
        }
        if remoteNewer && digestDiffers {
            let signedIn = local.signedInAt ?? local.addedAt
            return signedIn > item.signedInAt ? .export(local.id) : .updateCookies(item)
        }
        if remoteNewer { return .updateCookies(item) }
        if digestDiffers { return .export(local.id) }
        return nil
    }

    /// `different_user` and `extra_workspaces` change nothing. Otherwise the newer sign-in wins, and a tie
    /// goes to the account whose UUID string is larger so every Mac picks the same winner.
    private static func identityActions(local: AccountRecord, remote: SyncedAccount) -> [SyncAction] {
        let remoteTeams = Dictionary(uniqueKeysWithValues: remote.teams.map { ($0.id, $0) })
        var conflicts: [SyncAction] = []
        for team in local.teams {
            guard let other = remoteTeams[team.id] else { continue }
            if team.user != other.user {
                conflicts.append(.conflict(team: team.id, reason: "different_user"))
            }
        }
        if let extra = local.teams.first(where: { remoteTeams[$0.id] == nil }) {
            conflicts.append(.conflict(team: extra.id, reason: "extra_workspaces"))
        }
        if !conflicts.isEmpty { return conflicts }
        let localWhen = local.signedInAt ?? local.addedAt
        if remote.signedInAt > localWhen {
            return [.replaceLocal(loser: local.id, winner: remote)]
        }
        if localWhen > remote.signedInAt {
            return [.export(local.id), .tombstone(remote.account)]
        }
        if remote.account.rawValue.uuidString > local.id.rawValue.uuidString {
            return [.replaceLocal(loser: local.id, winner: remote)]
        }
        return [.export(local.id), .tombstone(remote.account)]
    }
}
