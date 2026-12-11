import Foundation
import SlackRemoteCore
@testable import SlackRemoteWeb
import Testing

@MainActor
struct SessionSyncTests {
    @Test func failedImportAddsNothingAndIsNotRetried() async throws {
        let fixture = try Fixture()
        fixture.pool.failImports = true
        let item = fixture.item()
        fixture.keychain.seed(account: fixture.id.rawValue.uuidString, data: try item.encoded(), modified: item.updatedAt)
        let first = await fixture.sync.runPass(now: item.updatedAt)
        #expect(first.imported.isEmpty)
        #expect(fixture.pool.records.isEmpty)
        #expect(fixture.pool.stageCount == 1)
        _ = await fixture.sync.runPass(now: item.updatedAt.addingTimeInterval(60))
        #expect(fixture.pool.stageCount == 1)
        #expect(fixture.pool.records.isEmpty)
    }

    @Test func importDoesNotEchoAnExport() async throws {
        let fixture = try Fixture()
        let item = fixture.item()
        fixture.keychain.seed(account: fixture.id.rawValue.uuidString, data: try item.encoded(), modified: item.updatedAt)
        let first = await fixture.sync.runPass(now: item.updatedAt)
        #expect(first.imported.map(\.id) == [fixture.id])
        #expect(fixture.pool.records.map(\.id) == [fixture.id])
        #expect(fixture.keychain.writeCount == 0)
        await fixture.sync.exportIfNeeded(fixture.id)
        #expect(fixture.keychain.writeCount == 0)
        let second = await fixture.sync.runPass(now: item.updatedAt.addingTimeInterval(60))
        #expect(second.exported.isEmpty)
        #expect(second.imported.isEmpty)
        #expect(fixture.keychain.writeCount == 0)
    }

    @Test func missingEntitlementReportsUnavailable() async throws {
        let fixture = try Fixture()
        fixture.keychain.listError = SyncUnavailable.noEntitlement
        let report = await fixture.sync.runPass()
        #expect(report.status == .unavailable)
        #expect(report.detail == SyncReport.noEntitlementDetail)
        #expect(fixture.pool.stageCount == 0)
    }

    @MainActor
    private final class Fixture {
        let id = AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!)
        let pool = FakePool()
        let keychain = InMemorySyncKeychain()
        let sync: SessionSync
        let directory: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let url = directory.appendingPathComponent("sync.json")
            sync = SessionSync(pool: pool, keychain: keychain, stateURL: url)
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }

        func item() -> SyncedAccount {
            let when = Date(timeIntervalSince1970: 1_700_000_000)
            let team = AccountRecord.Team(id: TeamID("T0123ABCD")!, name: "GIF Monger",
                                         url: URL(string: "https://gif.slack.com/")!, user: UserID("U0123ABCD")!,
                                         userName: "ada")
            let cookie = SyncedCookie(name: "d", value: "session-secret", domain: ".slack.com", path: "/",
                                     expires: nil, secure: true, httpOnly: true, sameSite: nil)
            return SyncedAccount(account: id, teams: [team], addedAt: when, signedInAt: when, updatedAt: when,
                                cookies: [cookie])
        }
    }

    @MainActor
    private final class FakePool: SyncPool {
        var records: [AccountRecord] = []
        var failImports = false
        private(set) var stageCount = 0
        private var digests: [AccountID: String] = [:]
        private var staged: AccountID?

        func cookieDigest(for account: AccountID) async -> String? { digests[account] }

        func exportCookies(for account: AccountID) async -> [SyncedCookie] { [] }

        func stageImport(_ item: SyncedAccount) async -> SyncStageOutcome {
            stageCount += 1
            if failImports { return .failed(cookieDigest: nil) }
            let digest = CookieDigest.dCookie(in: item.cookies) ?? ""
            digests[item.account] = digest
            staged = item.account
            return .verified(cookieDigest: digest)
        }

        func discardStaged(_ account: AccountID) async {
            if staged == account { staged = nil }
        }

        func adoptStaged(_ record: AccountRecord) throws {
            records.append(record)
            staged = nil
        }

        func applyCookies(_ item: SyncedAccount) async -> SyncStageOutcome {
            .failed(cookieDigest: nil)
        }

        func update(_ record: AccountRecord) throws {
            guard let index = records.firstIndex(where: { $0.id == record.id }) else {
                throw AccountStore.InvalidFile.unreadable
            }
            records[index] = record
        }

        func remove(_ id: AccountID, tombstone: Bool) async throws {
            records.removeAll { $0.id == id }
        }
    }
}
