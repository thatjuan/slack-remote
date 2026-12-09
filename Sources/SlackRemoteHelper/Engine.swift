import Foundation
import os
import SlackRemoteCore
import SlackRemoteWeb

/// Builds the dependencies for a typed call and encodes its reply.
@MainActor
final class Engine {
    private let pool: SessionPool?
    private let settings: SettingsStore?
    private let approvals: ApprovalCenter
    private let startup: Task<Void, Error>
    private let eventHub: EventHub?
    private let conversations = ConversationDirectory()
    private let sentMessages = SentMessages()
    private var accountUI: AccountUI?
    private var userDirectories: [TeamID: UserDirectory] = [:]
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    init(pool: SessionPool?, settings: SettingsStore?, approvals: ApprovalCenter) {
        self.pool = pool
        self.settings = settings
        self.approvals = approvals
        eventHub = pool.map { pool in
            EventHub(pool: pool) { team in
                // EventHub's shared RTM socket is ungated; WatchRequest enforces access rules per event.
                let api = try await Self.api(for: team, until: Date().addingTimeInterval(15), pool: pool)
                let ticket: RTMTicket = try await api.call("rtm.connect", [
                    "batch_presence_aware": "1", "presence_sub": "false",
                ])
                guard let url = URL(string: ticket.url) else {
                    throw RemoteError.slackAPI(method: "rtm.connect", error: "invalid_response")
                }
                return url
            }
        }
        startup = Task { try await pool?.start() }
    }

    private struct RTMTicket: Decodable { let url: String }

    func useMenu(_ menu: StatusMenu) {
        accountUI = AccountUI(
            add: { [weak menu] wait, deadline in
                guard let menu else { throw RemoteError.sessionUnavailable }
                return try await menu.addAccount(wait: wait, deadline: deadline)
            },
            remove: { [weak menu, weak self] id in
                guard let menu, let self else { throw RemoteError.sessionUnavailable }
                guard let settings = self.settings else { throw RemoteError.configInvalid }
                if let records = await self.pool?.records,
                   let record = records.first(where: { $0.id == id }) {
                    try settings.currentAccess.checkRemoval(of: record)
                }
                try await menu.removeAccount(id)
            }
        )
    }

    func waitUntilReady() async throws {
        try await startup.value
    }

    func perform(_ call: HelperProtocol.Call, file: FileHandle?,
                 emit: @escaping @Sendable (Data) throws -> Void) async -> HelperServer.Reply {
        let operation = call.operation.body
        let activity = type(of: operation).streamsOutput ? nil : ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: "slack-remote \(call.command)"
        )
        defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
        let deadline = Date().addingTimeInterval(call.timeout)
        let warnings = OSAllocatedUnfairLock(initialState: [String]())
        do {
            guard call.timeout.isFinite, call.timeout > 0 else { throw RemoteError.timeout }
            guard let settings else { throw RemoteError.configInvalid }
            try await waitUntilReady()
            try Task.checkCancellation()
            guard Date() < deadline else { throw RemoteError.timeout }
            guard let pool, let accountUI else { throw RemoteError.sessionUnavailable }
            let config = try call.configPath.flatMap { try Config.load(from: URL(fileURLWithPath: $0)) }
            let policy: @Sendable () -> AccessPolicy = { settings.currentAccess }
            let safeMode = settings.currentSafeMode
            let approvals = self.approvals
            let approve: @Sendable (ApprovalRequest) async throws -> Date = { request in
                let current = settings.currentSafeMode
                guard current.enabled else { return deadline }
                let decision: ApprovalDecision = await approvals.decide(request, timeout: current.timeout)
                switch decision {
                case .approved:
                    return Date().addingTimeInterval(call.timeout)
                case .denied:
                    throw RemoteError.approvalDenied(reason: .denied)
                case .timedOut:
                    throw RemoteError.approvalDenied(reason: .timedOut)
                case .cancelled:
                    throw RemoteError.interrupted
                }
            }
            let context = OperationContext(
                deadline: deadline,
                config: config,
                file: file,
                upload: { team, user, url, file, size, deadline in
                    try policy().check(.write, team: team)
                    try await FileUploader.post(to: url, file: file, size: size, deadline: deadline) { url in
                        let selection = try await AccountSelection.resolve(team, in: pool.records, policy: policy())
                        guard selection.team.user == user else { throw RemoteError.accountMismatch }
                        let transport = await WebTransport(pool: pool, accountID: selection.account.id)
                        return try await transport.uploadCookies(for: team, to: url)
                    }
                },
                helperVersion: version,
                accounts: {
                    let records = await pool.records
                    return policy().visibleAccounts(in: records)
                },
                allAccounts: { await pool.records },
                policy: policy,
                safeMode: safeMode,
                approve: approve,
                api: { team in try await Self.api(for: team, until: deadline, pool: pool, policy: policy) },
                apiUntil: { team, until in try await Self.api(for: team, until: until, pool: pool, policy: policy) },
                users: { team in await self.users(team) },
                conversations: conversations,
                watch: { [eventHub] team in
                    guard let eventHub else { throw RemoteError.sessionUnavailable }
                    return try await eventHub.subscribe(team)
                },
                emit: emit,
                sentMessages: sentMessages,
                ui: accountUI,
                warn: { warning in warnings.withLock { $0.append(warning) } }
            )
            return await perform(operation, command: call.command, context: context, warnings: warnings)
        } catch {
            return failure(call.command, error: remoteError(error), result: nil as Bool?)
        }
    }

    /// Lists conversations for a workspace without applying access rules, so Settings can manage locked workspaces.
    func channels(for team: TeamID) async throws -> [ChannelsResult.Row] {
        try await waitUntilReady()
        guard let pool else { throw RemoteError.sessionUnavailable }
        let deadline = Date().addingTimeInterval(30)
        let api = try Self.api(for: team, until: deadline, pool: pool)
        let context = OperationContext(
            deadline: deadline,
            config: nil,
            helperVersion: version,
            accounts: { await pool.records },
            api: { _ in api },
            users: { team in await self.users(team) },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in }),
            warn: { _ in }
        )
        return try await ChannelsRequest(team: team, source: .member, limit: 5000, allowPartial: true)
            .run(in: context).channels
    }

    private static func api(for team: TeamID?, until deadline: Date, pool: SessionPool,
                            policy: (@Sendable () -> AccessPolicy)? = nil) throws -> SlackAPI {
        let current = policy?() ?? AccessPolicy()
        let selection = try AccountSelection.resolve(team, in: pool.records, policy: current)
        let transport = WebTransport(pool: pool, accountID: selection.account.id)
        let workspace = selection.team
        let gate = policy.map { SlackAPI.policyGate(team: workspace.id, policy: $0) }
        return SlackAPI(team: workspace.id, user: workspace.user, deadline: deadline, gate: gate, makeTransport: {
            SessionRefreshingTransport(base: transport, teamName: workspace.name, deadline: deadline,
                                       refresh: { await transport.refresh(for: workspace.id) },
                                       signOut: { try await transport.markSignedOut(team: workspace.id) })
        })
    }

    private func users(_ team: TeamID) -> UserDirectory {
        if let directory = userDirectories[team] { return directory }
        let directory = UserDirectory()
        userDirectories[team] = directory
        return directory
    }

    private func perform<Op: RemoteOperation>(_ op: Op, command: String, context: OperationContext,
                                               warnings: OSAllocatedUnfairLock<[String]>) async -> HelperServer.Reply {
        do {
            let result = try await op.run(in: context)
            try Task.checkCancellation()
            if Op.streamsOutput { return .init(status: 0) }
            return .init(stdout: try Envelope.success(command, result: result, warnings: warnings.withLock { $0 }),
                         status: 0)
        } catch let error as OperationFailure<Op.Output> {
            return failure(command, error: error.error, warnings: warnings.withLock { $0 }, result: error.result)
        } catch {
            return failure(command, error: remoteError(error), warnings: warnings.withLock { $0 }, result: nil as Bool?)
        }
    }

    private func remoteError(_ error: Error) -> RemoteError {
        if Task.isCancelled || error is CancellationError { return .interrupted }
        return error as? RemoteError ?? .internalError(operation: "run_command")
    }

    private func failure<Output: Encodable>(_ command: String, error: RemoteError, warnings: [String] = [],
                                            result: Output?) -> HelperServer.Reply {
        let bytes = try? Envelope.failure(command, error: error, warnings: warnings, result: result)
        return .init(stderr: bytes ?? Data(), status: error.exitStatus)
    }
}
