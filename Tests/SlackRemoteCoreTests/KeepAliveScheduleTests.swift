import Foundation
import SlackRemoteCore
import Testing

struct KeepAliveScheduleTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func newAccountsAreDueAtOnce() {
        var schedule = KeepAliveSchedule()
        let first = AccountID()
        let second = AccountID()

        schedule.sync(active: [first, second], now: start)

        #expect(schedule.entries[first] == .init(
            nextCheck: start,
            nextReload: start.addingTimeInterval(KeepAliveSchedule.reloadInterval)
        ))
        #expect(schedule.entries[second] == .init(
            nextCheck: start,
            nextReload: start.addingTimeInterval(KeepAliveSchedule.reloadInterval)
        ))

        let due = schedule.due(at: start)
        #expect(due.count == 2)
        #expect(Set(due.map(\.id)) == [first, second])
        #expect(due.allSatisfy { $0.check && !$0.reload })

        // Re-syncing preserves existing entries and schedules both flags when both are due.
        let oneDayLater = start.addingTimeInterval(KeepAliveSchedule.reloadInterval)
        schedule.sync(active: [first, second], now: oneDayLater)
        let bothDue = schedule.due(at: oneDayLater)
        #expect(bothDue.count == 2)
        #expect(bothDue.allSatisfy { $0.check && $0.reload })
    }

    @Test func successAndFailureIntervals() {
        var schedule = KeepAliveSchedule()
        let account = AccountID()
        schedule.sync(active: [account], now: start)

        // Check failure uses retry interval; reload stays unchanged.
        schedule.record(account, check: true, reload: false, succeeded: false, now: start, jitter: 1.0)
        #expect(schedule.entries[account]?.nextCheck == start.addingTimeInterval(KeepAliveSchedule.retryInterval))
        #expect(schedule.entries[account]?.nextReload == start.addingTimeInterval(KeepAliveSchedule.reloadInterval))
        #expect(schedule.due(at: start).isEmpty)

        // Retry succeeds and returns to the normal check interval.
        let retryTime = start.addingTimeInterval(KeepAliveSchedule.retryInterval)
        let dueAtRetry = schedule.due(at: retryTime)
        #expect(dueAtRetry.count == 1)
        #expect(dueAtRetry[0].check && !dueAtRetry[0].reload)

        schedule.record(account, check: true, reload: false, succeeded: true, now: retryTime, jitter: 1.0)
        #expect(schedule.entries[account]?.nextCheck == retryTime.addingTimeInterval(KeepAliveSchedule.checkInterval))

        // Reload failure uses retry interval; reload success uses reload interval.
        let reloadTime = start.addingTimeInterval(KeepAliveSchedule.reloadInterval)
        schedule.record(account, check: false, reload: true, succeeded: false, now: reloadTime, jitter: 1.0)
        #expect(schedule.entries[account]?.nextReload == reloadTime.addingTimeInterval(KeepAliveSchedule.retryInterval))

        let reloadRetry = reloadTime.addingTimeInterval(KeepAliveSchedule.retryInterval)
        schedule.record(account, check: false, reload: true, succeeded: true, now: reloadRetry, jitter: 1.0)
        #expect(schedule.entries[account]?.nextReload == reloadRetry.addingTimeInterval(KeepAliveSchedule.reloadInterval))
    }

    @Test func jitterAppliedToSuccessOnly() {
        var schedule = KeepAliveSchedule()
        let first = AccountID()
        let second = AccountID()
        schedule.sync(active: [first, second], now: start)

        schedule.record(first, check: true, reload: true, succeeded: true, now: start, jitter: 0.9)
        #expect(schedule.entries[first]?.nextCheck == start.addingTimeInterval(KeepAliveSchedule.checkInterval * 0.9))
        #expect(schedule.entries[first]?.nextReload == start.addingTimeInterval(KeepAliveSchedule.reloadInterval * 0.9))

        schedule.record(second, check: true, reload: true, succeeded: true, now: start, jitter: 1.1)
        #expect(schedule.entries[second]?.nextCheck == start.addingTimeInterval(KeepAliveSchedule.checkInterval * 1.1))
        #expect(schedule.entries[second]?.nextReload == start.addingTimeInterval(KeepAliveSchedule.reloadInterval * 1.1))

        // Failures always wait the fixed retry interval regardless of jitter.
        schedule.record(first, check: true, reload: true, succeeded: false, now: start, jitter: 1.1)
        #expect(schedule.entries[first]?.nextCheck == start.addingTimeInterval(KeepAliveSchedule.retryInterval))
        #expect(schedule.entries[first]?.nextReload == start.addingTimeInterval(KeepAliveSchedule.retryInterval))
    }

    @Test func syncDropsSignedOutAndRemovedAccounts() {
        var schedule = KeepAliveSchedule()
        let active = AccountID()
        let dropped = AccountID()
        schedule.sync(active: [active, dropped], now: start)

        let later = start.addingTimeInterval(600)
        schedule.sync(active: [active], now: later)
        #expect(schedule.entries[active] != nil)
        #expect(schedule.entries[dropped] == nil)

        // Recording for a dropped account is ignored.
        schedule.record(dropped, check: true, reload: false, succeeded: false, now: later, jitter: 1.0)
        #expect(schedule.entries[dropped] == nil)

        // Signing in again puts the account back on the schedule as due immediately.
        let rejoined = start.addingTimeInterval(1200)
        schedule.sync(active: [active, dropped], now: rejoined)
        #expect(schedule.entries[dropped]?.nextCheck == rejoined)
        #expect(schedule.entries[dropped]?.nextReload == rejoined.addingTimeInterval(KeepAliveSchedule.reloadInterval))
    }

    @Test func didWakePullsChecksForwardOnlyPastThreshold() {
        var schedule = KeepAliveSchedule()
        let first = AccountID()
        let second = AccountID()
        schedule.sync(active: [first, second], now: start)
        schedule.record(first, check: true, reload: false, succeeded: true, now: start, jitter: 1.0)
        schedule.record(second, check: true, reload: false, succeeded: true, now: start, jitter: 1.0)

        let expectedCheck = start.addingTimeInterval(KeepAliveSchedule.checkInterval)
        let expectedReload = start.addingTimeInterval(KeepAliveSchedule.reloadInterval)

        // Exactly at the threshold does not pull checks forward.
        let atThreshold = start.addingTimeInterval(KeepAliveSchedule.wakeThreshold)
        schedule.didWake(now: atThreshold, lastPass: start)
        #expect(schedule.entries[first]?.nextCheck == expectedCheck)
        #expect(schedule.entries[second]?.nextCheck == expectedCheck)

        // Past the threshold pulls every entry's nextCheck to now without moving nextReload.
        let pastThreshold = start.addingTimeInterval(KeepAliveSchedule.wakeThreshold + 1)
        schedule.didWake(now: pastThreshold, lastPass: start)
        #expect(schedule.entries[first]?.nextCheck == pastThreshold)
        #expect(schedule.entries[second]?.nextCheck == pastThreshold)
        #expect(schedule.entries[first]?.nextReload == expectedReload)
        #expect(schedule.entries[second]?.nextReload == expectedReload)

        // A wake with no prior pass also pulls checks forward.
        schedule.record(first, check: true, reload: false, succeeded: true, now: pastThreshold, jitter: 1.0)
        let laterWake = pastThreshold.addingTimeInterval(60)
        schedule.didWake(now: laterWake, lastPass: nil)
        #expect(schedule.entries[first]?.nextCheck == laterWake)
    }

    @Test func nextDeadlinePicksEarliestDate() {
        var schedule = KeepAliveSchedule()
        #expect(schedule.nextDeadline() == nil)

        let first = AccountID()
        let second = AccountID()
        schedule.sync(active: [first, second], now: start)

        schedule.record(first, check: true, reload: false, succeeded: true, now: start, jitter: 1.0)
        schedule.record(second, check: true, reload: false, succeeded: false, now: start, jitter: 1.0)
        #expect(schedule.nextDeadline() == start.addingTimeInterval(KeepAliveSchedule.retryInterval))

        // When a reload is earlier than every check, nextDeadline returns that reload.
        let nearReload = start.addingTimeInterval(KeepAliveSchedule.reloadInterval - 600)
        schedule.record(first, check: true, reload: false, succeeded: true, now: nearReload, jitter: 1.0)
        schedule.record(second, check: true, reload: false, succeeded: true, now: nearReload, jitter: 1.0)
        #expect(schedule.nextDeadline() == start.addingTimeInterval(KeepAliveSchedule.reloadInterval))
    }
}
