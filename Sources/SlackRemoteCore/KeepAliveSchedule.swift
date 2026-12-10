import Foundation

/// Decides when each account's background session check and client reload are due.
public struct KeepAliveSchedule: Sendable, Equatable {
    public static let checkInterval: TimeInterval = 4 * 3600
    public static let reloadInterval: TimeInterval = 24 * 3600
    public static let retryInterval: TimeInterval = 15 * 60
    public static let wakeThreshold: TimeInterval = 3600

    public struct Entry: Sendable, Equatable {
        public var nextCheck: Date
        public var nextReload: Date

        public init(nextCheck: Date, nextReload: Date) {
            self.nextCheck = nextCheck
            self.nextReload = nextReload
        }
    }

    public private(set) var entries: [AccountID: Entry] = [:]

    public init() {}

    /// Adds new active accounts as due now and drops accounts that are gone or signed out.
    public mutating func sync(active: [AccountID], now: Date) {
        let activeSet = Set(active)
        entries = entries.filter { activeSet.contains($0.key) }
        for id in active where entries[id] == nil {
            entries[id] = Entry(nextCheck: now, nextReload: now.addingTimeInterval(Self.reloadInterval))
        }
    }

    /// Accounts whose check or reload is due at `now`.
    public func due(at now: Date) -> [(id: AccountID, check: Bool, reload: Bool)] {
        entries.keys
            .sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
            .compactMap { id in
                guard let entry = entries[id] else { return nil }
                let check = entry.nextCheck <= now
                let reload = entry.nextReload <= now
                guard check || reload else { return nil }
                return (id: id, check: check, reload: reload)
            }
    }

    /// Records an outcome. `jitter` is a factor in 0.9...1.1 supplied by the caller so tests stay deterministic.
    public mutating func record(_ id: AccountID, check: Bool, reload: Bool, succeeded: Bool, now: Date, jitter: Double) {
        guard var entry = entries[id] else { return }
        if check {
            entry.nextCheck = now.addingTimeInterval(succeeded ? Self.checkInterval * jitter : Self.retryInterval)
        }
        if reload {
            entry.nextReload = now.addingTimeInterval(succeeded ? Self.reloadInterval * jitter : Self.retryInterval)
        }
        entries[id] = entry
    }

    /// After a wake, pulls every entry's `nextCheck` to `now` if the last pass was longer ago than `wakeThreshold`.
    public mutating func didWake(now: Date, lastPass: Date?) {
        if let lastPass, now.timeIntervalSince(lastPass) <= Self.wakeThreshold {
            return
        }
        for id in entries.keys {
            entries[id]?.nextCheck = now
        }
    }

    /// The earliest future `nextCheck` or `nextReload`, for the keeper's sleep.
    public func nextDeadline() -> Date? {
        entries.values.flatMap { [$0.nextCheck, $0.nextReload] }.min()
    }
}
