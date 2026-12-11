import AppKit
import Foundation
import os
import SlackRemoteCore

/// Result of installing cookies and checking that Slack still signs in as the stored user.
public enum SyncStageOutcome: Equatable {
    case verified(cookieDigest: String)
    case failed(cookieDigest: String?)
}

/// The account inventory SessionSync drives. Tests supply a fake so WebKit stays out of the planner pass.
@MainActor
public protocol SyncPool: AnyObject {
    var records: [AccountRecord] { get }
    /// SHA-256 hex of the profile's `d` cookie, or nil when that cookie is absent.
    func cookieDigest(for account: AccountID) async -> String?
    /// Slack cookies eligible for sync. Values stay inside this array and are not logged.
    func exportCookies(for account: AccountID) async -> [SyncedCookie]
    /// Install cookies in a new profile, refresh, and verify. Does not add the account.
    func stageImport(_ item: SyncedAccount) async -> SyncStageOutcome
    func discardStaged(_ account: AccountID) async
    /// Add a verified staged profile. Must not ask sync to export it.
    func adoptStaged(_ record: AccountRecord) throws
    /// Replace an existing profile's Slack cookies, then refresh and verify.
    func applyCookies(_ item: SyncedAccount) async -> SyncStageOutcome
    func update(_ record: AccountRecord) throws
    func remove(_ id: AccountID, tombstone: Bool) async throws
}

/// Copies Slack account cookies through iCloud Keychain and applies what other Macs have stored.
@MainActor
public final class SessionSync {
    private static let log = Logger(subsystem: "com.thatjuan.slack-remote.helper", category: "sync")
    private static let passInterval: Duration = .seconds(300)
    private static let cookieExportGap: TimeInterval = 60

    public enum MenuSync: Equatable {
        case on, off, unavailable
    }

    private enum Availability: Equatable {
        case unprobed
        case available
        case noEntitlement
        case keychainUnavailable
    }

    private let pool: SyncPool
    private let keychain: SyncKeychain
    private let stateURL: URL
    private var state = SyncState()
    private var loaded = false
    private var fileBroken = false
    private var availability: Availability = .unprobed
    private var cache: [AccountID: SyncedAccount] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingPasses: [CheckedContinuation<SyncReport, Never>] = []
    private var lastCookieExport: [AccountID: Date] = [:]
    private var schedule: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    public var onChange: (() -> Void)?

    public init(pool: SyncPool, keychain: SyncKeychain, stateURL: URL = SyncStateStore.fileURL) {
        self.pool = pool
        self.keychain = keychain
        self.stateURL = stateURL
    }

    /// Probe the keychain, run one pass when sync is on, then repeat every five minutes and on wake.
    public func start() async {
        guard schedule == nil else { return }
        ensureLoaded()
        await probe()
        if state.enabled, availability == .available {
            _ = await runPass()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.runScheduledPass() }
        }
        schedule = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.passInterval)
                guard let self else { return }
                await self.runScheduledPass()
            }
        }
    }

    public var menuSync: MenuSync {
        switch availability {
        case .available:
            return state.enabled ? .on : .off
        case .unprobed, .noEntitlement, .keychainUnavailable:
            return .unavailable
        }
    }

    public func toggleEnabled() {
        ensureLoaded()
        guard availability == .available else { return }
        state.enabled.toggle()
        save()
        onChange?()
        if state.enabled {
            Task { await self.runPass() }
        }
    }

    /// Current status without running a pass. `doctor` uses this so sync never fails the command.
    public func statusReport() -> SyncReport {
        ensureLoaded()
        switch availability {
        case .available where state.enabled:
            return SyncReport(status: .on, syncedAccountIDs: syncedIDs())
        case .available:
            return SyncReport(status: .off, detail: SyncReport.offDetail, syncedAccountIDs: syncedIDs())
        case .noEntitlement:
            return .unavailable(SyncReport.noEntitlementDetail)
        case .unprobed, .keychainUnavailable:
            return .unavailable(SyncReport.keychainUnavailableDetail)
        }
    }

    /// Run one pass. A request that arrives mid-pass waits for a single follow-up pass.
    public func runPass(now: Date = Date()) async -> SyncReport {
        ensureLoaded()
        if availability == .unprobed { await probe() }
        if availability != .available { return unavailableReport() }
        guard state.enabled else {
            return SyncReport(status: .off, detail: SyncReport.offDetail, syncedAccountIDs: syncedIDs())
        }
        if busy {
            return await withCheckedContinuation { pendingPasses.append($0) }
        }
        return await exclusive {
            var report = await self.performPass(now: now)
            while !self.pendingPasses.isEmpty {
                let waiting = self.pendingPasses
                self.pendingPasses = []
                report = await self.performPass(now: Date())
                waiting.forEach { $0.resume(returning: report) }
            }
            return report
        }
    }

    /// Sign-in, Sign In Again, and Add Workspace. No export when the recorded `d` digest is unchanged.
    func accountChanged(_ id: AccountID) {
        Task { await self.exportIfNeeded(id) }
    }

    /// Cookie observer entry. Ignores every cookie except `d`, and exports at most once a minute.
    func noteCookieChange(account: AccountID, digest: String) {
        ensureLoaded()
        guard state.enabled, availability == .available else { return }
        guard state.accounts[account]?.cookieDigest != digest else { return }
        let now = Date()
        if let last = lastCookieExport[account], now.timeIntervalSince(last) < Self.cookieExportGap { return }
        lastCookieExport[account] = now
        Task { await self.exportIfNeeded(account) }
    }

    /// Best-effort tombstone before the local profile is deleted. A keychain failure still allows removal.
    func writeTombstone(for record: AccountRecord) async {
        ensureLoaded()
        guard state.enabled else { return }
        if availability == .unprobed { await probe() }
        guard availability == .available else {
            Self.log.error("Could not write a removal tombstone; iCloud Keychain is unavailable")
            return
        }
        await exclusive { await self.performTombstone(record, now: Date()) }
    }

    func exportIfNeeded(_ id: AccountID) async {
        ensureLoaded()
        guard state.enabled, availability == .available else { return }
        await exclusive {
            guard self.pool.records.contains(where: { $0.id == id }) else { return }
            let digest = await self.pool.cookieDigest(for: id) ?? ""
            if self.state.accounts[id]?.cookieDigest == digest { return }
            _ = await self.export(id, now: Date())
        }
    }

    private func runScheduledPass() async {
        ensureLoaded()
        guard state.enabled else { return }
        if availability != .available { await probe() }
        guard availability == .available else { return }
        _ = await runPass()
    }

    private func probe() async {
        do {
            _ = try keychain.list()
            setAvailability(.available)
        } catch {
            setAvailability(availability(for: error))
        }
    }

    private func exclusive<T>(_ work: () async -> T) async -> T {
        while busy {
            await withCheckedContinuation { waiters.append($0) }
        }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        return await work()
    }

    private func performPass(now: Date) async -> SyncReport {
        let remote: [SyncedAccount]
        do {
            remote = try loadRemote()
            setAvailability(.available)
        } catch {
            return noteKeychainFailure(error)
        }
        var digests: [AccountID: String] = [:]
        for record in pool.records {
            digests[record.id] = await pool.cookieDigest(for: record.id) ?? ""
        }
        let actions = SyncPlanner.plan(local: pool.records, state: state, remote: remote,
                                       localCookieDigests: digests, now: now)
        var report = SyncReport(status: .on)
        for action in actions {
            guard state.enabled else { break }
            switch action {
            case .export(let id):
                if let account = await export(id, now: now) { report.exported.append(account) }
            case .importNew(let item):
                if await importNew(item) { report.imported.append(touched(item)) }
            case .updateCookies(let item):
                if await updateCookies(item) { report.updated.append(touched(item)) }
            case .removeLocal(let id):
                if let account = await removeLocal(id) { report.removed.append(account) }
            case .replaceLocal(let loser, let winner):
                switch await replace(loser: loser, winner: winner) {
                case .replaced(let removed):
                    report.removed.append(removed)
                    report.imported.append(touched(winner))
                case .conflict(let team):
                    report.conflicts.append(SyncReport.Conflict(team: team, reason: "winner_unverified"))
                case .skipped:
                    break
                }
            case .tombstone(let id):
                await tombstoneRemote(id, now: now)
            case .conflict(let team, let reason):
                report.conflicts.append(SyncReport.Conflict(team: team, reason: reason))
            case .prune(let id):
                prune(id)
            }
        }
        report.syncedAccountIDs = syncedIDs()
        return report
    }

    private func importNew(_ item: SyncedAccount) async -> Bool {
        if state.accounts[item.account]?.itemUpdatedAt == item.updatedAt,
           !pool.records.contains(where: { $0.id == item.account }) {
            return false
        }
        let outcome = await pool.stageImport(item)
        switch outcome {
        case .failed:
            await pool.discardStaged(item.account)
            remember(item.account, updatedAt: item.updatedAt, digest: "")
            Self.log.error("Import failed for account \(item.account.rawValue.uuidString, privacy: .public)")
            return false
        case .verified(let digest):
            remember(item.account, updatedAt: item.updatedAt, digest: digest)
            let record = AccountRecord(id: item.account, teams: item.teams, state: .active,
                                       addedAt: item.addedAt, signedInAt: item.signedInAt)
            do {
                try pool.adoptStaged(record)
            } catch {
                await pool.discardStaged(item.account)
                Self.log.error("Could not save imported account \(item.account.rawValue.uuidString, privacy: .public)")
                return false
            }
            return true
        }
    }

    private func updateCookies(_ item: SyncedAccount) async -> Bool {
        guard var record = pool.records.first(where: { $0.id == item.account }) else { return false }
        let outcome = await pool.applyCookies(item)
        switch outcome {
        case .verified(let digest):
            record.teams = item.teams
            record.state = .active
            record.signedInAt = item.signedInAt
            do { try pool.update(record) } catch {
                Self.log.error("Could not save updated account \(item.account.rawValue.uuidString, privacy: .public)")
                return false
            }
            remember(item.account, updatedAt: item.updatedAt, digest: digest)
            return true
        case .failed(let digest):
            record.state = .signedOut
            do { try pool.update(record) } catch {
                Self.log.error("Could not mark account \(item.account.rawValue.uuidString, privacy: .public) signed out")
            }
            remember(item.account, updatedAt: item.updatedAt, digest: digest ?? state.accounts[item.account]?.cookieDigest ?? "")
            Self.log.error("Cookie update failed verification for account \(item.account.rawValue.uuidString, privacy: .public)")
            return false
        }
    }

    private enum ReplaceOutcome {
        case replaced(SyncReport.Account)
        case conflict(TeamID)
        case skipped
    }

    private func replace(loser: AccountID, winner: SyncedAccount) async -> ReplaceOutcome {
        guard let team = winner.teams.first?.id else { return .skipped }
        if state.accounts[winner.account]?.itemUpdatedAt == winner.updatedAt,
           !pool.records.contains(where: { $0.id == winner.account }) {
            return .conflict(team)
        }
        let loserTeams = pool.records.first { $0.id == loser }?.teams.map(\.id) ?? []
        switch await pool.stageImport(winner) {
        case .failed:
            await pool.discardStaged(winner.account)
            remember(winner.account, updatedAt: winner.updatedAt, digest: "")
            Self.log.error("Replacement account \(winner.account.rawValue.uuidString, privacy: .public) failed verification")
            return .conflict(team)
        case .verified(let digest):
            remember(winner.account, updatedAt: winner.updatedAt, digest: digest)
            do {
                try await pool.remove(loser, tombstone: false)
                let record = AccountRecord(id: winner.account, teams: winner.teams, state: .active,
                                           addedAt: winner.addedAt, signedInAt: winner.signedInAt)
                try pool.adoptStaged(record)
            } catch {
                await pool.discardStaged(winner.account)
                Self.log.error("Could not replace account \(loser.rawValue.uuidString, privacy: .public)")
                return .conflict(team)
            }
            state.accounts[loser] = nil
            save()
            return .replaced(SyncReport.Account(id: loser, teams: loserTeams))
        }
    }

    private func removeLocal(_ id: AccountID) async -> SyncReport.Account? {
        guard let record = pool.records.first(where: { $0.id == id }) else { return nil }
        let account = touched(record)
        do {
            try await pool.remove(id, tombstone: false)
        } catch {
            Self.log.error("Could not remove account \(id.rawValue.uuidString, privacy: .public)")
            return nil
        }
        state.accounts[id] = nil
        save()
        return account
    }

    private func export(_ id: AccountID, now: Date) async -> SyncReport.Account? {
        guard let record = pool.records.first(where: { $0.id == id }) else { return nil }
        let cookies = await pool.exportCookies(for: id).filter { cookie in
            SyncedCookie.isSlackDomain(cookie.domain) && (cookie.expires.map { $0 > now } ?? true)
        }
        let item = SyncedAccount(account: id, teams: record.teams, addedAt: record.addedAt,
                                 signedInAt: record.signedInAt ?? record.addedAt, updatedAt: now, cookies: cookies)
        do {
            try keychain.write(id.rawValue.uuidString, label: label(for: record), data: try item.encoded())
        } catch {
            noteKeychainFailure(error)
            Self.log.error("Export failed for account \(id.rawValue.uuidString, privacy: .public)")
            return nil
        }
        cache[id] = item
        let digest: String
        if let fromCookies = CookieDigest.dCookie(in: cookies) {
            digest = fromCookies
        } else {
            digest = await pool.cookieDigest(for: id) ?? ""
        }
        remember(id, updatedAt: now, digest: digest)
        return touched(record)
    }

    private func tombstoneRemote(_ id: AccountID, now: Date) async {
        guard var item = cache[id] else { return }
        item.removedAt = now
        item.updatedAt = now
        item.cookies = []
        await write(item, digest: state.accounts[id]?.cookieDigest ?? "")
    }

    private func performTombstone(_ record: AccountRecord, now: Date) async {
        let item = SyncedAccount(account: record.id, teams: record.teams, addedAt: record.addedAt,
                                 signedInAt: record.signedInAt ?? record.addedAt, updatedAt: now,
                                 removedAt: now, cookies: [])
        await write(item, digest: state.accounts[record.id]?.cookieDigest ?? "")
    }

    private func write(_ item: SyncedAccount, digest: String) async {
        let record = AccountRecord(id: item.account, teams: item.teams, state: .active, addedAt: item.addedAt)
        do {
            try keychain.write(item.account.rawValue.uuidString, label: label(for: record), data: try item.encoded())
        } catch {
            noteKeychainFailure(error)
            Self.log.error("Could not write keychain item for account \(item.account.rawValue.uuidString, privacy: .public)")
            return
        }
        cache[item.account] = item
        remember(item.account, updatedAt: item.updatedAt, digest: digest)
    }

    private func prune(_ id: AccountID) {
        do {
            try keychain.delete(id.rawValue.uuidString)
        } catch {
            Self.log.error("Could not prune tombstone \(id.rawValue.uuidString, privacy: .public)")
            return
        }
        cache[id] = nil
    }

    private func loadRemote() throws -> [SyncedAccount] {
        let listed = try keychain.list()
        var seen = Set<AccountID>()
        var items: [SyncedAccount] = []
        for (account, modified) in listed {
            guard let uuid = UUID(uuidString: account) else {
                Self.log.error("Ignored a keychain item whose account name is not a UUID")
                continue
            }
            let id = AccountID(rawValue: uuid)
            seen.insert(id)
            if let known = state.accounts[id]?.itemUpdatedAt, modified <= known, let cached = cache[id] {
                items.append(cached)
                continue
            }
            guard let data = try keychain.read(account) else { continue }
            switch SyncedAccount.decode(data, accountKey: account) {
            case .success(let item):
                cache[id] = item
                items.append(item)
            case .failure(let reason):
                Self.log.error("Rejected synced account \(account, privacy: .public): \(reason.rawValue, privacy: .public)")
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        return items
    }

    private func remember(_ id: AccountID, updatedAt: Date, digest: String) {
        state.accounts[id] = SyncState.Entry(itemUpdatedAt: updatedAt, cookieDigest: digest)
        save()
    }

    private func label(for record: AccountRecord) -> String {
        "SlackRemote: \(record.teams.map(\.name).joined(separator: ", "))"
    }

    private func touched(_ record: AccountRecord) -> SyncReport.Account {
        SyncReport.Account(id: record.id, teams: record.teams.map(\.id))
    }

    private func touched(_ item: SyncedAccount) -> SyncReport.Account {
        SyncReport.Account(id: item.account, teams: item.teams.map(\.id))
    }

    private func syncedIDs() -> [AccountID] {
        pool.records.map(\.id).filter { state.accounts[$0] != nil }
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        do {
            state = try SyncStateStore.load(from: stateURL)
        } catch {
            Self.log.error("Could not read sync state; sync is off")
            state = SyncState(enabled: false)
            fileBroken = true
        }
    }

    private func save() {
        guard !fileBroken else { return }
        do {
            try SyncStateStore.save(state, to: stateURL)
        } catch {
            Self.log.error("Could not write sync state")
            fileBroken = true
        }
    }

    private func unavailableReport() -> SyncReport {
        switch availability {
        case .noEntitlement:
            return .unavailable(SyncReport.noEntitlementDetail)
        case .unprobed, .keychainUnavailable, .available:
            return .unavailable(SyncReport.keychainUnavailableDetail)
        }
    }

    @discardableResult
    private func noteKeychainFailure(_ error: Error) -> SyncReport {
        setAvailability(availability(for: error))
        if let status = error as? SyncKeychainStatus {
            Self.log.error("Sync keychain failed (\(status.status, privacy: .public))")
        }
        return unavailableReport()
    }

    private func availability(for error: Error) -> Availability {
        switch error as? SyncUnavailable {
        case .noEntitlement:
            return .noEntitlement
        case .keychainUnavailable, nil:
            return .keychainUnavailable
        }
    }

    private func setAvailability(_ next: Availability) {
        guard availability != next else { return }
        availability = next
        onChange?()
    }
}
