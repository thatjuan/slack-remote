import Foundation

public struct WatchSummary: Encodable, Sendable {
    public let matched: Int
}

/// Streams events selected by conversation scope and event filters.
public struct WatchRequest: RemoteOperation, Equatable {
    public static let streamsOutput = true
    public let filter: WatchFilter
    public let since: String?
    public let count: Int?
    public let duration: Double?

    public init(filter: WatchFilter, since: String? = nil, count: Int? = nil, duration: Double? = nil) {
        self.filter = filter
        self.since = since
        self.count = count
        self.duration = duration
    }

    public func run(in context: OperationContext) async throws -> WatchSummary {
        let startedAt = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Date().timeIntervalSince1970)
        guard let emit = context.emit else { throw RemoteError.sessionUnavailable }
        guard count.map({ $0 > 0 }) ?? true, duration.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw RemoteError.unsafeText(reason: "invalid_watch_limit")
        }
        if let since, filter.hasBroadScope || filter.targets.isEmpty || !SlackTimestamp.isValid(since) {
            throw RemoteError.unsafeText(reason: "invalid_watch_since")
        }
        let matcher = try WatchFilter.Matcher(filter: filter)
        let workspaces = try await prepare(in: context)
        let subscriptions = try await setup(workspaces, deadline: context.deadline, discard: { $0.subscription.cancel() }) {
            let subscription = try await context.watch($0.team)
            return OpenWatch(workspace: $0, subscription: subscription)
        }
        defer { subscriptions.forEach { $0.subscription.cancel() } }

        let end = duration.map { ContinuousClock.now + clockDuration($0) }
        let output = WatchOutput(emit: emit, count: count, end: end)
        let summary: WatchSummary
        do {
            summary = try await withThrowingTaskGroup(of: Void.self) { group in
                for watch in subscriptions {
                    group.addTask {
                        try await consume(watch, startedAt: startedAt, matching: matcher, output: output, context: context)
                    }
                }
                if let end {
                    group.addTask { try await Task.sleep(until: end, tolerance: .zero, clock: .continuous) }
                }
                defer { group.cancelAll() }
                _ = try await group.next()
                return await output.finish()
            }
        } catch is CancellationError {
            throw OperationFailure(error: .interrupted, result: await output.finish())
        } catch RemoteError.interrupted {
            throw OperationFailure(error: .interrupted, result: await output.finish())
        }
        if let count, summary.matched < count {
            throw OperationFailure(error: .timeout, result: summary)
        }
        return summary
    }

    private struct OpenWatch: Sendable {
        let workspace: WatchWorkspace
        let subscription: EventSubscription
    }

    private func prepare(in context: OperationContext) async throws -> [WatchWorkspace] {
        let records = await context.accounts()
        let destinations = try Set(filter.targets.map { try $0.resolve(using: context.config) })
        let byTeam = Dictionary(grouping: destinations, by: \.team)
        var teams = Set(byTeam.keys)
        if filter.hasBroadScope {
            if let team = filter.team { teams.insert(team) }
            else { teams.formUnion(records.filter { $0.state == .active }.flatMap { $0.teams.map(\.id) }) }
        }
        guard !teams.isEmpty else { throw RemoteError.noAccount(team: filter.team) }
        return try await setup(Array(teams), deadline: context.deadline) { team in
            let policy = context.policy()
            let workspace = try AccountSelection.resolve(team, in: records, policy: policy).team
            var conversations: [ConversationID: ConversationDirectory.Info] = [:]
            if let targets = byTeam[team] {
                for destination in targets {
                    try policy.check(.read, team: team, conversation: destination.conversation)
                }
                let api = try await context.api(team)
                for destination in targets {
                    conversations[destination.conversation] = try await context.conversations.info(
                        for: destination.conversation, using: api, verify: true
                    )
                }
            }
            return WatchWorkspace(team: team, user: workspace.user, userName: workspace.userName,
                                  namedConversations: Set(conversations.keys),
                                  conversations: conversations)
        }
    }

    /// Share the setup deadline across validation and all initial connections.
    private func setup<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], deadline: Date, discard: (Output) -> Void = { _ in },
        run: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw RemoteError.timeout }
        return try await withThrowingTaskGroup(of: Output.self) { group in
            group.addTask {
                try await Task.sleep(for: clockDuration(remaining), tolerance: .zero)
                throw RemoteError.timeout
            }
            for input in inputs { group.addTask { try await run(input) } }
            var results: [Output] = []
            do {
                for _ in inputs {
                    if let result = try await group.next() { results.append(result) }
                }
                guard Date() < deadline else { throw RemoteError.timeout }
                group.cancelAll()
                return results
            } catch {
                group.cancelAll()
                results.forEach(discard)
                while let result = await group.nextResult() {
                    if case .success(let value) = result { discard(value) }
                }
                throw error
            }
        }
    }

    private func consume(_ watch: OpenWatch, startedAt: String, matching matcher: WatchFilter.Matcher,
                         output: WatchOutput, context: OperationContext) async throws {
        let workspace = watch.workspace
        var checkpoints: [ConversationID: String] = [:]
        var replayed: [ConversationID: Set<String>] = [:]

        func deliver(_ change: SlackEvent.Change, backfill: Bool = false) async throws -> Bool {
            try Task.checkCancellation()
            let conversation = change.conversation
            if change.kind == .message, replayed[conversation]?.contains(change.ts) == true { return false }
            guard let event = try await makeEvent(change, in: workspace, matching: matcher,
                                                  backfill: backfill, context: context) else { return false }
            let stop = try await output.event(event, team: workspace.team, ts: change.ts)
            if !filter.hasBroadScope {
                // Edits and reactions can refer to older messages, so the checkpoint only advances.
                checkpoints[conversation] = max(checkpoints[conversation] ?? change.ts, change.ts)
            }
            if backfill { replayed[conversation, default: []].insert(change.ts) }
            return stop
        }

        func backfill(resumingFrom oldest: (ConversationID) -> String) async throws -> Bool {
            var messages: [SlackEvent.Change] = []
            for conversation in workspace.namedConversations.sorted(by: { $0.rawValue < $1.rawValue }) {
                if context.policy().isBlocked(conversation, in: workspace.team) { continue }
                let bound = oldest(conversation)
                let api = try await context.apiUntil(workspace.team, Date().addingTimeInterval(15))
                let history = try await WatchHistory.load(conversation, since: bound, thread: filter.thread, using: api)
                if history.truncated, try await output.gap(team: workspace.team, reason: .backfillLimit, since: bound) {
                    return true
                }
                messages.append(contentsOf: history.messages)
            }
            for change in messages.sorted(by: { $0.ts < $1.ts }) {
                if try await deliver(change, backfill: true) { return true }
            }
            // Keep recent IDs across consecutive gaps, including when the next history response is empty.
            for (conversation, timestamps) in replayed where timestamps.count > WatchHistory.limit {
                replayed[conversation] = Set(timestamps.sorted().suffix(WatchHistory.limit))
            }
            return false
        }

        // Subscription buffers the live items until history has been emitted.
        if let since, try await backfill(resumingFrom: { _ in since }) { return }
        for try await item in watch.subscription.items {
            switch item {
            case .gap(let reason, _):
                if context.policy().isLocked(workspace.team) { break }
                if filter.hasBroadScope {
                    if try await output.gap(team: workspace.team, reason: reason) { return }
                } else if try await backfill(resumingFrom: { checkpoints[$0] ?? startedAt }) {
                    return
                }
            case .event(.change(let change)):
                if try await deliver(change) { return }
            case .event:
                break
            }
        }
        try Task.checkCancellation()
        throw RemoteError.sessionUnavailable
    }

    private func makeEvent(_ change: SlackEvent.Change, in workspace: WatchWorkspace, matching matcher: WatchFilter.Matcher,
                           backfill: Bool, context: OperationContext) async throws -> WatchEvent? {
        guard !context.policy().isBlocked(change.conversation, in: workspace.team) else { return nil }
        guard matcher.matchesFilters(change, viewer: workspace.user) else { return nil }
        let known = workspace.conversations[change.conversation]
        let scoped = matcher.matchesScope(change, in: workspace, kind: known?.kind)
        guard scoped || matcher.watchesDMs(in: workspace.team) else { return nil }

        let destination = Destination(team: workspace.team, conversation: change.conversation)
        let mayBeOwnChange = change.user == workspace.user.rawValue ||
            (change.user == nil && (change.kind == .edit || change.kind == .delete))
        let fromCli = change.kind == .reaction ? false : await context.sentMessages.contains(
            destination, ts: change.ts, waitForInFlight: mayBeOwnChange
        )
        guard matcher.allowsCliPost(fromCli) else { return nil }

        let info: ConversationDirectory.Info?
        if backfill {
            info = known
        } else {
            info = try await lookup {
                let api = try await context.apiUntil(workspace.team, Date().addingTimeInterval(15))
                return try await context.conversations.info(for: change.conversation, using: api)
            } ?? known
        }
        let kind = info?.kind ?? (change.conversation.kind == .directMessage ? .dm : nil)
        guard scoped || matcher.matchesScope(change, in: workspace, kind: kind) else { return nil }

        let author = change.kind == .delete ? nil : change.user.flatMap { UserID($0) }
        let ids = Set([author, info?.directUser].compactMap { $0 }).subtracting([workspace.user])
        var names: [UserID: String] = [:]
        if !ids.isEmpty {
            names = try await lookup {
                let directory = await context.users(workspace.team)
                let api = try await context.apiUntil(workspace.team, Date().addingTimeInterval(15))
                return try await directory.names(for: ids, using: api)
            } ?? [:]
        }
        names[workspace.user] = workspace.userName
        return WatchEvent(change, in: workspace, kind: kind,
                          conversationName: info?.directUser.flatMap { names[$0] } ?? info?.name,
                          userName: author.flatMap { names[$0] }, fromCli: fromCli, backfill: backfill)
    }

    /// Metadata requests can fail while a live socket is recovering from network loss.
    private func lookup<Value>(_ get: () async throws -> Value) async throws -> Value? {
        do { return try await get() }
        catch let error as RemoteError where error.code == "account_signed_out" { throw error }
        catch { try Task.checkCancellation(); return nil }
    }
}

private func clockDuration(_ seconds: Double) -> Duration {
    // Duration's Double initializer requires a value representable in its integer seconds field.
    .seconds(min(seconds, Double(Int64.max / 2)))
}

/// Serializes output and the shared match limit across the workspace consumers of one watch.
private actor WatchOutput {
    private let emit: @Sendable (Data) throws -> Void
    private let count: Int?
    private let end: ContinuousClock.Instant?
    private var matched = 0
    private var since: [TeamID: String] = [:]
    private var finished = false

    init(emit: @escaping @Sendable (Data) throws -> Void, count: Int?, end: ContinuousClock.Instant?) {
        self.emit = emit
        self.count = count
        self.end = end
    }

    private var shouldStop: Bool {
        finished || matched == count || end.map { ContinuousClock.now >= $0 } == true
    }

    func event(_ event: WatchEvent, team: TeamID, ts: String) throws -> Bool {
        try Task.checkCancellation()
        guard !shouldStop else { return true }
        try emit(event.line())
        since[team] = ts
        matched += 1
        return shouldStop
    }

    func gap(team: TeamID, reason: GapReason, since bound: String? = nil) throws -> Bool {
        try Task.checkCancellation()
        guard !shouldStop else { return true }
        try emit(WatchEvent(team: team, reason: reason, since: bound ?? since[team]).line())
        return false
    }

    func finish() -> WatchSummary {
        finished = true
        return WatchSummary(matched: matched)
    }
}
