/// Resolve a team to its account and workspace identity.
public struct AccountSelection: Sendable {
    public let account: AccountRecord
    public let team: AccountRecord.Team

    public static func resolve(_ team: TeamID?, in accounts: [AccountRecord],
                               policy: AccessPolicy = AccessPolicy()) throws -> AccountSelection {
        if let team, policy.isLocked(team) {
            throw RemoteError.policyDenied(reason: .workspaceLocked, team: team, conversation: nil)
        }
        let visible = policy.visibleAccounts(in: accounts)
        if let team {
            for account in visible {
                guard let workspace = account.teams.first(where: { $0.id == team }) else { continue }
                guard account.state == .active else { throw RemoteError.accountSignedOut(team: workspace.name) }
                return Self(account: account, team: workspace)
            }
            throw RemoteError.noAccount(team: team)
        }

        let available = visible.filter { $0.state == .active }.flatMap { account in
            account.teams.map { Self(account: account, team: $0) }
        }
        guard let first = available.first else { throw RemoteError.noAccount(team: nil) }
        guard available.count == 1 else {
            throw RemoteError.teamRequired(teams: available.map(\.team.id).sorted { $0.rawValue < $1.rawValue })
        }
        return first
    }
}
