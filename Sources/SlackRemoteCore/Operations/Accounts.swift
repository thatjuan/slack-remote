/// Return the helper's account inventory without opening any Slack views.
public struct AccountsListRequest: RemoteOperation, Equatable {
    public struct Output: Encodable, Sendable {
        public struct Account: Encodable, Sendable {
            public let id: String
            public let state: AccountRecord.State
            public let teams: [AccountRecord.Team]
        }
        public let accounts: [Account]
    }

    public init() {}

    public func run(in context: OperationContext) async throws -> Output {
        let accounts = await context.accounts()
        return Output(accounts: accounts.map {
            .init(id: $0.id.rawValue.uuidString, state: $0.state, teams: $0.teams)
        })
    }
}

/// Open a sign-in window and optionally wait for the recorded teams.
public struct AccountsAddRequest: RemoteOperation, Equatable {
    public struct Output: Encodable, Sendable {
        public let opened: Bool
        public let added: [TeamID]?
    }

    public let wait: Bool

    public init(wait: Bool = false) {
        self.wait = wait
    }

    public func run(in context: OperationContext) async throws -> Output {
        let added = try await context.ui.add(wait, context.deadline)
        return Output(opened: true, added: added)
    }
}

/// Remove an account by the ID returned by accounts list.
public struct AccountsRemoveRequest: RemoteOperation, Equatable {
    public struct Output: Encodable, Sendable {
        public let removed: Bool
    }

    public let id: AccountID

    public init(id: AccountID) {
        self.id = id
    }

    public func run(in context: OperationContext) async throws -> Output {
        let accounts = await context.allAccounts()
        guard let account = accounts.first(where: { $0.id == id }),
              let first = account.teams.first else {
            throw RemoteError.noAccount(team: nil)
        }
        try context.policy().checkRemoval(of: account)
        let names = account.teams.map(\.name).joined(separator: ", ")
        let request = ApprovalRequest(command: "accounts remove", team: first.id, teamName: first.name,
                                      userName: first.userName,
                                      summary: "remove account and sign out of \(names)")
        _ = try await context.approve(request)
        try await context.ui.remove(id)
        return Output(removed: true)
    }
}

/// Run one iCloud session pass. It never asks for safe-mode approval.
public struct AccountsSyncRequest: RemoteOperation, Equatable {
    public struct Output: Encodable, Sendable, Equatable {
        public struct Conflict: Encodable, Sendable, Equatable {
            public let team: String
            public let reason: String

            public init(team: String, reason: String) {
                self.team = team
                self.reason = reason
            }
        }

        public let status: String
        public let imported: [String]
        public let updated: [String]
        public let removed: [String]
        public let exported: [String]
        public let conflicts: [Conflict]
        public let detail: String?

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(status, forKey: .status)
            try container.encode(imported, forKey: .imported)
            try container.encode(updated, forKey: .updated)
            try container.encode(removed, forKey: .removed)
            try container.encode(exported, forKey: .exported)
            try container.encode(conflicts, forKey: .conflicts)
            try container.encodeIfPresent(detail, forKey: .detail)
        }

        private enum CodingKeys: String, CodingKey {
            case status, imported, updated, removed, exported, conflicts, detail
        }
    }

    public init() {}

    public func run(in context: OperationContext) async throws -> Output {
        let report = await context.syncNow()
        let policy = context.policy()
        func visible(_ accounts: [SyncReport.Account]) -> [String] {
            accounts.compactMap { account in
                guard account.teams.contains(where: { !policy.isLocked($0) }) else { return nil }
                return account.id.rawValue.uuidString
            }
        }
        let conflicts = report.conflicts.filter { !policy.isLocked($0.team) }.map {
            Output.Conflict(team: $0.team.rawValue, reason: $0.reason)
        }
        return Output(status: report.status.rawValue, imported: visible(report.imported),
                      updated: visible(report.updated), removed: visible(report.removed),
                      exported: visible(report.exported), conflicts: conflicts,
                      detail: report.status == .on ? nil : report.detail)
    }
}
