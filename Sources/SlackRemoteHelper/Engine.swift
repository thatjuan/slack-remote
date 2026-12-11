import Foundation
import os
import SlackRemoteCore
import SlackRemoteWeb

/// Builds the dependencies for a typed call and encodes its reply.
@MainActor
final class Engine {
    private final class CallRecorder: Sendable {
        private struct State {
            var team: TeamID?
            var resolvedTeam: AccountRecord.Team?
            var approval: ApprovalDecision?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func noteRequestedTeam(_ team: TeamID?) {
            guard let team else { return }
            state.withLock { if $0.team == nil { $0.team = team } }
        }

        func noteResolvedTeam(_ team: AccountRecord.Team) {
            state.withLock {
                if $0.team == nil { $0.team = team.id }
                if $0.resolvedTeam == nil { $0.resolvedTeam = team }
            }
        }

        func noteApproval(_ decision: ApprovalDecision) {
            state.withLock { $0.approval = decision }
        }

        var snapshot: (team: TeamID?, resolvedTeam: AccountRecord.Team?, approval: ApprovalDecision?) {
            state.withLock { ($0.team, $0.resolvedTeam, $0.approval) }
        }
    }

    private struct ExecutionOutcome {
        let reply: HelperServer.Reply
        let description: ActivityDescription
        let error: RemoteError?
    }

    private let pool: SessionPool?
    private let settings: SettingsStore?
    private let approvals: ApprovalCenter
    private let activityLog: ActivityLog?
    private let hasLoggedActivityError = OSAllocatedUnfairLock(initialState: false)
    private let startup: Task<Void, Error>
    private var retentionTask: Task<Void, Never>?
    private var sessionKeeper: SessionKeeper?
    private let sessionSync: SessionSync?
    private let eventHub: EventHub?
    private let conversations = ConversationDirectory()
    private let sentMessages = SentMessages()
    private var accountUI: AccountUI?
    private var userDirectories: [TeamID: UserDirectory] = [:]
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    init(pool: SessionPool?, settings: SettingsStore?, approvals: ApprovalCenter, activityLog: ActivityLog? = nil) {
        self.pool = pool
        self.settings = settings
        self.approvals = approvals
        self.activityLog = activityLog
        eventHub = pool.map { pool in
            EventHub(pool: pool) { team in
                // EventHub's shared RTM socket is ungated; WatchRequest enforces access rules per event.
                let (api, _) = try await Self.apiWithTeam(for: team, until: Date().addingTimeInterval(15), pool: pool)
                let ticket: RTMTicket = try await api.call("rtm.connect", [
                    "batch_presence_aware": "1", "presence_sub": "false",
                ])
                guard let url = URL(string: ticket.url) else {
                    throw RemoteError.slackAPI(method: "rtm.connect", error: "invalid_response")
                }
                return url
            }
        }
        if let pool {
            let adapter = SessionPoolSyncAdapter(pool: pool)
            let sync = SessionSync(pool: adapter, keychain: SecItemSyncKeychain())
            adapter.sync = sync
            adapter.connect()
            sessionSync = sync
        } else {
            sessionSync = nil
        }
        let sync = sessionSync
        startup = Task {
            try await pool?.start()
            await sync?.start()
        }
        startRetentionPruning()
        sessionKeeper = pool.map { SessionKeeper(engine: self, pool: $0) }
    }

    var syncMenu: SessionSync? { sessionSync }

    private struct RTMTicket: Decodable { let url: String }

    func useMenu(_ menu: StatusMenu) {
        sessionSync?.onChange = { [weak menu] in menu?.noteSyncChange() }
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

    func perform(_ call: HelperProtocol.Call, file: FileHandle?, client: ClientProcess? = nil,
                 emit: @escaping @Sendable (Data) throws -> Void) async -> HelperServer.Reply {
        let startedAt = Date()
        let startClock = ContinuousClock.now
        let operation = call.operation.body
        let activity = type(of: operation).streamsOutput ? nil : ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: "slack-remote \(call.command)"
        )
        defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
        let deadline = Date().addingTimeInterval(call.timeout)
        let warnings = OSAllocatedUnfairLock(initialState: [String]())
        let recorder = CallRecorder()
        var loadedConfig: Config?
        let outcome: ExecutionOutcome
        do {
            guard call.timeout.isFinite, call.timeout > 0 else { throw RemoteError.timeout }
            guard let settings else { throw RemoteError.configInvalid }
            try await waitUntilReady()
            try Task.checkCancellation()
            guard Date() < deadline else { throw RemoteError.timeout }
            guard let pool, let accountUI else { throw RemoteError.sessionUnavailable }
            let sync = sessionSync
            let config = try call.configPath.flatMap { try Config.load(from: URL(fileURLWithPath: $0)) }
            loadedConfig = config
            let policy: @Sendable () -> AccessPolicy = { settings.currentAccess }
            let safeMode = settings.currentSafeMode
            let approvals = self.approvals
            let approve: @Sendable (ApprovalRequest) async throws -> Date = { request in
                recorder.noteRequestedTeam(request.team)
                let current = settings.currentSafeMode
                guard current.enabled else { return deadline }
                let decision: ApprovalDecision = await approvals.decide(request, timeout: current.timeout)
                recorder.noteApproval(decision)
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
                        return try await transport.sessionCookies(for: team, to: url)
                    }
                },
                download: { team, user, url, file, maxSize, expectedMimetype, deadline in
                    try policy().check(.read, team: team)
                    let selection = try await AccountSelection.resolve(team, in: pool.records, policy: policy())
                    guard selection.team.user == user else { throw RemoteError.accountMismatch }
                    let transport = await WebTransport(pool: pool, accountID: selection.account.id)
                    let cookies = try await transport.sessionCookies(for: team, to: url)
                    return try await FileDownloader.get(from: url, into: file, maxSize: maxSize,
                                                        expectedMimetype: expectedMimetype, deadline: deadline,
                                                        cookies: cookies)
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
                api: { team in
                    recorder.noteRequestedTeam(team)
                    let (api, workspace) = try await Self.apiWithTeam(for: team, until: deadline, pool: pool, policy: policy)
                    recorder.noteResolvedTeam(workspace)
                    return api
                },
                apiUntil: { team, until in
                    recorder.noteRequestedTeam(team)
                    let (api, workspace) = try await Self.apiWithTeam(for: team, until: until, pool: pool, policy: policy)
                    recorder.noteResolvedTeam(workspace)
                    return api
                },
                users: { team in await self.users(team) },
                conversations: conversations,
                watch: { [eventHub] team in
                    recorder.noteRequestedTeam(team)
                    guard let eventHub else { throw RemoteError.sessionUnavailable }
                    return try await eventHub.subscribe(team)
                },
                emit: emit,
                sentMessages: sentMessages,
                ui: accountUI,
                warn: { warning in warnings.withLock { $0.append(warning) } },
                syncStatus: {
                    await sync?.statusReport() ?? SyncReport.unavailable(SyncReport.noEntitlementDetail)
                },
                syncNow: {
                    guard let sync else { return SyncReport.unavailable(SyncReport.noEntitlementDetail) }
                    return await sync.runPass()
                }
            )
            outcome = await perform(operation, command: call.command, context: context, warnings: warnings)
        } catch {
            let remote = remoteError(error)
            outcome = ExecutionOutcome(
                reply: failure(call.command, error: remote, result: nil as Bool?),
                description: describeFailure(operation, config: loadedConfig),
                error: remote
            )
        }

        recordActivity(
            call: call,
            client: client,
            startedAt: startedAt,
            startClock: startClock,
            recorder: recorder,
            outcome: outcome
        )
        return outcome.reply
    }

    /// Lists conversations for a workspace without applying access rules, so Settings can manage locked workspaces.
    func channels(for team: TeamID) async throws -> [ChannelsResult.Row] {
        try await waitUntilReady()
        guard let pool else { throw RemoteError.sessionUnavailable }
        let deadline = Date().addingTimeInterval(30)
        let (api, _) = try Self.apiWithTeam(for: team, until: deadline, pool: pool)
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

    private func startRetentionPruning() {
        guard let activityLog else { return }
        let logError = self.logActivityErrorOnce
        settings?.onRetentionChange = { days in
            guard let days else { return }
            Task.detached(priority: .utility) {
                let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
                do {
                    try await activityLog.prune(olderThan: cutoff)
                } catch {
                    logError(error)
                }
            }
        }
        let settings = self.settings
        retentionTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                if let days = settings?.currentActivityRetentionDays {
                    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
                    do {
                        try await activityLog.prune(olderThan: cutoff)
                    } catch {
                        logError(error)
                    }
                }
                do {
                    try await Task.sleep(for: .seconds(3_600))
                } catch {
                    break
                }
            }
        }
    }

    private func recordActivity(call: HelperProtocol.Call, client: ClientProcess?, startedAt: Date,
                                startClock: ContinuousClock.Instant, recorder: CallRecorder,
                                outcome: ExecutionOutcome) {
        guard let activityLog else { return }
        let elapsed = startClock.duration(to: ContinuousClock.now).components
        let durationMs = max(0, Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000))
        let captured = recorder.snapshot
        let teamID = captured.resolvedTeam?.id ?? captured.team ?? teamFromError(outcome.error)
        let teamRecord = captured.resolvedTeam ?? teamID.flatMap { id in
            pool?.records.lazy.flatMap(\.teams).first(where: { $0.id == id })
        }
        let conversations = self.conversations
        let logError = self.logActivityErrorOnce

        // Record off the reply path so slow or failing disk I/O never delays or alters CLI output.
        Task.detached(priority: .utility) {
            let conversationName: String?
            if let explicit = outcome.description.conversationName, !explicit.isEmpty {
                conversationName = explicit
            } else if let teamID, let conversationID = outcome.description.conversation {
                conversationName = await conversations.cachedName(for: Destination(team: teamID, conversation: conversationID))
            } else {
                conversationName = nil
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let requestJSON = (try? encoder.encode(call.operation)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"

            let entry = ActivityLog.Entry(
                startedAt: startedAt,
                durationMs: durationMs,
                clientName: client?.name,
                clientPID: client?.pid,
                command: call.command,
                kind: outcome.description.kind,
                teamID: teamID,
                teamName: teamRecord?.name,
                userID: teamRecord?.user,
                userName: teamRecord?.userName,
                conversationID: outcome.description.conversation,
                conversationName: conversationName,
                summary: outcome.description.summary,
                approval: captured.approval,
                status: outcome.reply.status,
                errorCode: outcome.error?.code,
                requestJSON: requestJSON,
                resultJSON: outcome.description.resultJSON
            )
            do {
                try await activityLog.record(entry)
            } catch {
                logError(error)
            }
        }
    }

    private var logActivityErrorOnce: @Sendable (Error) -> Void {
        let logged = hasLoggedActivityError
        return { error in
            let shouldLog = logged.withLock { alreadyLogged -> Bool in
                guard !alreadyLogged else { return false }
                alreadyLogged = true
                return true
            }
            if shouldLog {
                NSLog("SlackRemote activity log failed: %@", error.localizedDescription)
            }
        }
    }

    private func teamFromError(_ error: RemoteError?) -> TeamID? {
        switch error {
        case .policyDenied(_, let team, _):
            return team
        case .noAccount(let team):
            return team
        default:
            return nil
        }
    }

    static func apiWithTeam(for team: TeamID?, until deadline: Date, pool: SessionPool,
                            policy: (@Sendable () -> AccessPolicy)? = nil) throws -> (SlackAPI, AccountRecord.Team) {
        let current = policy?() ?? AccessPolicy()
        let selection = try AccountSelection.resolve(team, in: pool.records, policy: current)
        let transport = WebTransport(pool: pool, accountID: selection.account.id)
        let workspace = selection.team
        let gate = policy.map { SlackAPI.policyGate(team: workspace.id, policy: $0) }
        let api = SlackAPI(team: workspace.id, user: workspace.user, deadline: deadline, gate: gate, makeTransport: {
            SessionRefreshingTransport(base: transport, teamName: workspace.name, deadline: deadline,
                                       refresh: { await transport.refresh(for: workspace.id) },
                                       signOut: { try await transport.markSignedOut(team: workspace.id) })
        })
        return (api, workspace)
    }

    private func users(_ team: TeamID) -> UserDirectory {
        if let directory = userDirectories[team] { return directory }
        let directory = UserDirectory()
        userDirectories[team] = directory
        return directory
    }

    private func perform<Op: RemoteOperation>(_ op: Op, command: String, context: OperationContext,
                                               warnings: OSAllocatedUnfairLock<[String]>) async -> ExecutionOutcome {
        do {
            let result = try await op.run(in: context)
            try Task.checkCancellation()
            let description = op.describe(result, config: context.config)
            if Op.streamsOutput {
                return ExecutionOutcome(reply: .init(status: 0), description: description, error: nil)
            }
            let stdout = try Envelope.success(command, result: result, warnings: warnings.withLock { $0 })
            return ExecutionOutcome(reply: .init(stdout: stdout, status: 0), description: description, error: nil)
        } catch let error as OperationFailure<Op.Output> {
            return ExecutionOutcome(
                reply: failure(command, error: error.error, warnings: warnings.withLock { $0 }, result: error.result),
                description: op.describe(error.result, config: context.config),
                error: error.error
            )
        } catch {
            let remote = remoteError(error)
            return ExecutionOutcome(
                reply: failure(command, error: remote, warnings: warnings.withLock { $0 }, result: nil as Bool?),
                description: op.describe(nil, config: context.config),
                error: remote
            )
        }
    }

    private func describeFailure<Op: RemoteOperation>(_ op: Op, config: Config?) -> ActivityDescription {
        op.describe(nil, config: config)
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
