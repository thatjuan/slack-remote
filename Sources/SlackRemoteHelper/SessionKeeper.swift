import AppKit
import Foundation
import os
import SlackRemoteCore
import SlackRemoteWeb

/// Runs background session checks and daily full-client reloads for active accounts.
@MainActor
final class SessionKeeper {
    private static let log = Logger(subsystem: "com.thatjuan.slack-remote.helper", category: "keepalive")
    private static let checkTimeout: TimeInterval = 30
    private static let wakeDelaySeconds: Double = 30

    private weak var engine: Engine?
    private let pool: SessionPool
    private var schedule = KeepAliveSchedule()
    private var lastPass: Date?
    private var ready = false
    private var isRunningPass = false
    private var loopTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    init(engine: Engine, pool: SessionPool) {
        self.engine = engine
        self.pool = pool
        pool.onAccountsChange = { [weak self] in
            self?.handleAccountsChange()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWake()
            }
        }
        loopTask = Task { [weak self] in
            await self?.run()
        }
    }

    private func run() async {
        guard let engine else { return }
        do {
            try await engine.waitUntilReady()
        } catch {
            return
        }
        ready = true
        while !Task.isCancelled {
            let now = Date()
            schedule.sync(active: activeAccountIDs(), now: now)
            let due = schedule.due(at: now)
            if due.isEmpty {
                let delay = schedule.nextDeadline().map {
                    min(max(0, $0.timeIntervalSince(now)), KeepAliveSchedule.checkInterval)
                } ?? KeepAliveSchedule.checkInterval
                await sleep(for: delay)
                continue
            }

            isRunningPass = true
            for item in due {
                guard !Task.isCancelled else { break }
                await process(item.id, check: item.check, reload: item.reload)
            }
            isRunningPass = false
            guard !Task.isCancelled else { break }
            lastPass = Date()
        }
    }

    private func process(_ id: AccountID, check: Bool, reload: Bool) async {
        guard let account = activeAccount(id) else {
            Self.log.info("Skipped account \(id.rawValue.uuidString, privacy: .public): no longer active")
            return
        }

        if check {
            switch await runCheck(for: account) {
            case .succeeded:
                Self.log.info("Check succeeded for account \(id.rawValue.uuidString, privacy: .public) (\(account.teams.count, privacy: .public) teams)")
                schedule.record(id, check: true, reload: false, succeeded: true, now: Date(), jitter: randomJitter())
            case .failed:
                schedule.record(id, check: true, reload: false, succeeded: false, now: Date(), jitter: randomJitter())
            case .signedOut, .skipped:
                // An account that is still active must stay scheduled, or the loop would find it due again at once.
                if activeAccount(id) != nil {
                    schedule.record(id, check: true, reload: false, succeeded: false, now: Date(), jitter: randomJitter())
                }
                return
            }
        }

        if reload {
            await runReload(for: id)
        }
    }

    private enum CheckOutcome {
        case succeeded
        case failed
        case signedOut
        case skipped
    }

    private func runCheck(for account: AccountRecord) async -> CheckOutcome {
        let id = account.id
        for team in account.teams {
            guard !Task.isCancelled else { return .skipped }
            guard let current = activeAccount(id),
                  current.teams.contains(where: { $0.id == team.id }) else {
                Self.log.info("Skipped check for account \(id.rawValue.uuidString, privacy: .public): account removed or signed out")
                return .skipped
            }
            do {
                let (api, _) = try Engine.apiWithTeam(
                    for: team.id,
                    until: Date().addingTimeInterval(Self.checkTimeout),
                    pool: pool
                )
                try await api.verifiedIdentity()
            } catch RemoteError.accountSignedOut {
                Self.log.notice("Check found account \(id.rawValue.uuidString, privacy: .public) team \(team.id.rawValue, privacy: .public) signed out")
                return .signedOut
            } catch RemoteError.noAccount {
                Self.log.info("Skipped check for account \(id.rawValue.uuidString, privacy: .public): account removed")
                return .skipped
            } catch RemoteError.accountMismatch {
                Self.log.error("Check failed for account \(id.rawValue.uuidString, privacy: .public) team \(team.id.rawValue, privacy: .public): account_mismatch")
                return .failed
            } catch {
                if Task.isCancelled { return .skipped }
                guard activeAccount(id) != nil else {
                    Self.log.info("Skipped check for account \(id.rawValue.uuidString, privacy: .public): account removed or signed out")
                    return .skipped
                }
                let reason = (error as? RemoteError)?.code ?? String(describing: type(of: error))
                Self.log.warning("Check failed for account \(id.rawValue.uuidString, privacy: .public) team \(team.id.rawValue, privacy: .public): \(reason, privacy: .public)")
                return .failed
            }
        }
        return .succeeded
    }

    private func runReload(for id: AccountID) async {
        guard let account = activeAccount(id), let firstTeam = account.teams.first else {
            Self.log.info("Skipped reload for account \(id.rawValue.uuidString, privacy: .public): no longer active")
            return
        }
        let result = await pool.reloadClient(for: firstTeam.id)
        guard !Task.isCancelled else { return }
        switch result {
        case .reloaded(let succeeded, let hadStoredToken, let before, let after):
            guard activeAccount(id) != nil else {
                Self.log.info("Skipped reload for account \(id.rawValue.uuidString, privacy: .public): account removed or signed out")
                return
            }
            let beforeText = before?.ISO8601Format() ?? "none"
            let afterText = after?.ISO8601Format() ?? "none"
            let outcome = succeeded ? "succeeded" : "failed"
            Self.log.notice("Reload \(outcome, privacy: .public) for account \(id.rawValue.uuidString, privacy: .public) team \(firstTeam.id.rawValue, privacy: .public): storedTokenBefore=\(hadStoredToken, privacy: .public) dCookieExpiryBefore=\(beforeText, privacy: .public) dCookieExpiryAfter=\(afterText, privacy: .public)")
            schedule.record(id, check: false, reload: true, succeeded: succeeded, now: Date(), jitter: randomJitter())
        case .skippedRefreshInProgress:
            Self.log.info("Skipped reload for account \(id.rawValue.uuidString, privacy: .public): refresh already running")
            schedule.record(id, check: false, reload: true, succeeded: false, now: Date(), jitter: randomJitter())
        case .unavailable:
            Self.log.info("Skipped reload for account \(id.rawValue.uuidString, privacy: .public): no longer active")
        }
    }

    private func handleAccountsChange() {
        guard ready else { return }
        schedule.sync(active: activeAccountIDs(), now: Date())
        nudge()
    }

    private func handleWake() {
        guard ready else { return }
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.wakeDelaySeconds), clock: .suspending)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isRunningPass else { return }
            let before = self.schedule
            let now = Date()
            self.schedule.didWake(now: now, lastPass: self.lastPass)
            if self.schedule != before {
                Self.log.info("System woke past wake threshold; running catch-up check")
                self.nudge()
            } else if !self.schedule.due(at: now).isEmpty {
                self.nudge()
            }
        }
    }

    private func activeAccountIDs() -> [AccountID] {
        pool.records
            .filter { $0.state == .active && !$0.teams.isEmpty }
            .map(\.id)
    }

    private func activeAccount(_ id: AccountID) -> AccountRecord? {
        pool.records.first { $0.id == id && $0.state == .active && !$0.teams.isEmpty }
    }

    private func sleep(for seconds: TimeInterval) async {
        guard seconds > 0, !Task.isCancelled else { return }
        let task = Task<Void, Never> {
            _ = try? await Task.sleep(for: .seconds(seconds), clock: .suspending)
        }
        sleepTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if sleepTask == task { sleepTask = nil }
    }

    private func nudge() {
        sleepTask?.cancel()
        sleepTask = nil
    }

    private func randomJitter() -> Double {
        Double.random(in: 0.9...1.1)
    }
}
