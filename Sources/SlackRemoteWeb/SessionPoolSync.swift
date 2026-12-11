import Foundation
import os
import SlackRemoteCore
import WebKit

/// WebKit side of session sync: cookie install, verification, and the `d` cookie observer.
@MainActor
public final class SessionPoolSyncAdapter: SyncPool {
    private static let log = Logger(subsystem: "com.thatjuan.slack-remote.helper", category: "sync")

    private let pool: SessionPool
    private var staged: [AccountID: SlackSession] = [:]
    private var observers: [AccountID: SlackCookieObserver] = [:]
    public weak var sync: SessionSync?

    public init(pool: SessionPool) {
        self.pool = pool
    }

    /// Point the pool at this adapter before `SessionPool.start` opens profiles.
    public func connect() {
        pool.sync = sync
        pool.onSessionStarted = { [weak self] id, session in self?.observe(id, session) }
        pool.onSessionEnded = { [weak self] id in self?.unobserve(id) }
    }

    public var records: [AccountRecord] { pool.records }

    public func cookieDigest(for account: AccountID) async -> String? {
        guard let store = pool.browserSession(for: account)?.dataStore else { return nil }
        let digest = await digest(in: store)
        return digest.isEmpty ? nil : digest
    }

    public func exportCookies(for account: AccountID) async -> [SyncedCookie] {
        guard let store = pool.browserSession(for: account)?.dataStore else { return [] }
        let now = Date()
        return await store.httpCookieStore.allCookies().compactMap { SyncedCookie.exported(from: $0, now: now) }
    }

    public func stageImport(_ item: SyncedAccount) async -> SyncStageOutcome {
        let store = WKWebsiteDataStore(forIdentifier: item.account.rawValue)
        await install(item.cookies, in: store, replacingSlackCookies: true)
        let session = SlackSession(dataStore: store)
        staged[item.account] = session
        return await verify(item, session: session, store: store)
    }

    public func discardStaged(_ account: AccountID) async {
        staged.removeValue(forKey: account)?.close()
        try? await SessionPool.removeStore(account.rawValue)
    }

    public func adoptStaged(_ record: AccountRecord) throws {
        guard let session = staged.removeValue(forKey: record.id) else {
            throw AccountStore.InvalidFile.unreadable
        }
        pool.silenceSyncNotifications()
        defer { pool.resumeSyncNotifications() }
        do {
            try pool.add(record, session: session)
        } catch {
            session.close()
            throw error
        }
    }

    public func applyCookies(_ item: SyncedAccount) async -> SyncStageOutcome {
        guard let session = pool.browserSession(for: item.account), let store = session.dataStore else {
            return .failed(cookieDigest: nil)
        }
        await install(item.cookies, in: store, replacingSlackCookies: true)
        return await verify(item, session: session, store: store)
    }

    public func update(_ record: AccountRecord) throws {
        pool.silenceSyncNotifications()
        defer { pool.resumeSyncNotifications() }
        try pool.update(record)
    }

    public func remove(_ id: AccountID, tombstone: Bool) async throws {
        unobserve(id)
        pool.silenceSyncNotifications()
        defer { pool.resumeSyncNotifications() }
        try await pool.remove(id, tombstone: tombstone)
    }

    private func observe(_ id: AccountID, _ session: SlackSession) {
        guard let store = session.dataStore, let sync else { return }
        observers[id]?.stop()
        observers[id] = SlackCookieObserver(account: id, store: store.httpCookieStore, sync: sync)
    }

    private func unobserve(_ id: AccountID) {
        observers.removeValue(forKey: id)?.stop()
    }

    private func install(_ cookies: [SyncedCookie], in store: WKWebsiteDataStore, replacingSlackCookies: Bool) async {
        if replacingSlackCookies {
            let existing = await store.httpCookieStore.allCookies()
            for cookie in existing where SyncedCookie.isSlackDomain(cookie.domain) {
                await store.httpCookieStore.deleteCookie(cookie)
            }
        }
        let now = Date()
        for cookie in cookies {
            guard SyncedCookie.isSlackDomain(cookie.domain) else { continue }
            if let expires = cookie.expires, expires <= now { continue }
            guard let http = cookie.httpCookie() else {
                Self.log.error("Dropped cookie \(cookie.name, privacy: .public); it could not be stored")
                continue
            }
            await store.httpCookieStore.setCookie(http)
        }
    }

    private func verify(_ item: SyncedAccount, session: SlackSession, store: WKWebsiteDataStore) async -> SyncStageOutcome {
        for team in item.teams {
            guard let recovered = await session.refresh(for: team.id) else {
                Self.log.error("Import could not refresh team \(team.id.rawValue, privacy: .public) in account \(item.account.rawValue.uuidString, privacy: .public)")
                return .failed(cookieDigest: await digest(in: store))
            }
            do {
                let identity = try await SignInAPI.identity(for: recovered, in: store)
                guard identity.ok, identity.user == team.user, identity.team == nil || identity.team == team.id.rawValue else {
                    Self.log.error("Import user mismatch for team \(team.id.rawValue, privacy: .public) in account \(item.account.rawValue.uuidString, privacy: .public)")
                    return .failed(cookieDigest: await digest(in: store))
                }
            } catch {
                Self.log.error("Import could not verify team \(team.id.rawValue, privacy: .public) in account \(item.account.rawValue.uuidString, privacy: .public)")
                return .failed(cookieDigest: await digest(in: store))
            }
        }
        return .verified(cookieDigest: await digest(in: store))
    }

    /// Hash of the `d` cookie. The value is not logged.
    private func digest(in store: WKWebsiteDataStore) async -> String {
        let cookies = await store.httpCookieStore.allCookies()
        guard let value = cookies.first(where: { $0.name == "d" && SyncedCookie.isSlackDomain($0.domain) })?.value else {
            return ""
        }
        return CookieDigest.sha256Hex(value)
    }
}

/// Watches one profile for changes to the `d` cookie. The store does not retain this object.
private final class SlackCookieObserver: NSObject, WKHTTPCookieStoreObserver {
    let account: AccountID
    private let store: WKHTTPCookieStore
    private weak var sync: SessionSync?

    init(account: AccountID, store: WKHTTPCookieStore, sync: SessionSync) {
        self.account = account
        self.store = store
        self.sync = sync
        super.init()
        store.add(self)
    }

    func stop() {
        store.remove(self)
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        let sync = self.sync
        let account = self.account
        Task { @MainActor in
            let cookies = await cookieStore.allCookies()
            guard let value = cookies.first(where: { $0.name == "d" && SyncedCookie.isSlackDomain($0.domain) })?.value else {
                return
            }
            sync?.noteCookieChange(account: account, digest: CookieDigest.sha256Hex(value))
        }
    }
}
