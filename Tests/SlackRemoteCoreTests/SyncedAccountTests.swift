import Foundation
import SlackRemoteCore
import Testing

struct SyncedAccountTests {
    private let account = AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!)
    private let other = AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!)
    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func rejectsForeignDomainsWrongVersionMismatchedKeyAndEmptyTeams() throws {
        let foreign = item(cookies: [cookie(domain: "accounts.google.com")])
        #expect(try rejection(foreign) == .foreignDomain)
        #expect(try rejection(item(cookies: [cookie(domain: "notslack.com")])) == .foreignDomain)
        #expect(try rejection(item(cookies: [cookie(domain: "slack.com.evil.com")])) == .foreignDomain)

        var wrongVersion = item()
        wrongVersion.version = 2
        #expect(try rejection(wrongVersion) == .wrongVersion)

        #expect(try SyncedAccount.decode(item().encoded(), accountKey: other.rawValue.uuidString).getError()
                == .accountMismatch)
        #expect(try rejection(item(teams: [])) == .emptyTeams)
        #expect(SyncedAccount.decode(Data("not-json".utf8), accountKey: account.rawValue.uuidString).getError()
                == .invalidJSON)
    }

    @Test func acceptsSlackDomainsAndTombstonesWithoutTeams() throws {
        for domain in ["slack.com", ".slack.com", "app.slack.com", ".app.slack.com"] {
            let decoded = try SyncedAccount.decode(item(cookies: [cookie(domain: domain)]).encoded(),
                                                   accountKey: account.rawValue.uuidString).get()
            #expect(decoded.cookies.map(\.domain) == [domain])
        }
        let tombstone = item(teams: [], removedAt: when, cookies: [])
        let decoded = try SyncedAccount.decode(tombstone.encoded(), accountKey: account.rawValue.uuidString).get()
        #expect(decoded.removedAt == when)
        let text = try String(data: tombstone.encoded(), encoding: .utf8)
        #expect(text?.contains("2023-11-14T22:13:20Z") == true)
    }

    @Test func cookieRoundTripDropsExpiredAndForeignCookies() throws {
        let expires = when.addingTimeInterval(3600)
        let cookie = SyncedCookie(name: "d", value: "session-secret", domain: ".slack.com", path: "/",
                                 expires: expires, secure: true, httpOnly: true, sameSite: "lax")
        let http = try #require(cookie.httpCookie())
        #expect(http.name == "d")
        #expect(http.isSecure)
        #expect(http.isHTTPOnly)
        #expect(http.domain == ".slack.com")
        #expect(CookieDigest.sha256Hex(http.value) == CookieDigest.sha256Hex("session-secret"))
        let exported = try #require(SyncedCookie.exported(from: http, now: when))
        #expect(exported.expires == expires)
        #expect(SyncedCookie.exported(from: http, now: expires) == nil)

        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: "sid", .value: "other", .domain: "accounts.google.com", .path: "/",
        ]
        let google = try #require(HTTPCookie(properties: properties))
        #expect(SyncedCookie.exported(from: google, now: when) == nil)
        properties[.domain] = ".slack.com"
        properties[.expires] = when.addingTimeInterval(-1)
        let expired = try #require(HTTPCookie(properties: properties))
        #expect(SyncedCookie.exported(from: expired, now: when) == nil)
    }

    @Test func syncStateRoundTripUsesPrivateISO8601File() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("sync.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var state = SyncState()
        state.accounts[account] = .init(itemUpdatedAt: when, cookieDigest: "abc")
        try SyncStateStore.save(state, to: url)
        #expect(try SyncStateStore.load(from: url) == state)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("2023-11-14T22:13:20Z"))
        #expect(try SyncStateStore.load(from: url.deletingLastPathComponent().appendingPathComponent("missing.json"))
                == SyncState())
    }

    private func item(teams: [AccountRecord.Team]? = nil, removedAt: Date? = nil,
                     cookies: [SyncedCookie]? = nil) -> SyncedAccount {
        let workspace = AccountRecord.Team(id: TeamID("T0123ABCD")!, name: "GIF Monger",
                                          url: URL(string: "https://gif.slack.com/")!, user: UserID("U0123ABCD")!,
                                          userName: "ada")
        return SyncedAccount(account: account, teams: teams ?? [workspace], addedAt: when, signedInAt: when,
                            updatedAt: when, removedAt: removedAt, cookies: cookies ?? [cookie(domain: ".slack.com")])
    }

    private func cookie(domain: String) -> SyncedCookie {
        SyncedCookie(name: "d", value: "session-secret", domain: domain, path: "/", expires: nil,
                    secure: true, httpOnly: true, sameSite: nil)
    }

    private func rejection(_ item: SyncedAccount) throws -> SyncedAccount.Rejection? {
        try SyncedAccount.decode(item.encoded(), accountKey: account.rawValue.uuidString).getError()
    }
}

private extension Result where Failure == SyncedAccount.Rejection {
    func getError() -> Failure? {
        switch self {
        case .success: return nil
        case .failure(let error): return error
        }
    }
}
