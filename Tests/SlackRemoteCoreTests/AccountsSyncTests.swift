import Foundation
import SlackRemoteCore
import Testing

struct AccountsSyncTests {
    @Test func syncResultOmitsDetailWhenOnAndHidesLockedWorkspaces() async throws {
        let visibleTeam = TeamID("T0123ABCD")!
        let lockedTeam = TeamID("T0LOCKED1")!
        let visible = AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!)
        let locked = AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!)
        let report = SyncReport(
            status: .on,
            imported: [.init(id: visible, teams: [visibleTeam]), .init(id: locked, teams: [lockedTeam])],
            updated: [],
            removed: [.init(id: locked, teams: [lockedTeam])],
            exported: [.init(id: visible, teams: [visibleTeam])],
            conflicts: [
                .init(team: lockedTeam, reason: "different_user"),
                .init(team: visibleTeam, reason: "extra_workspaces"),
            ])
        let output = try await AccountsSyncRequest().run(in: context(report: report, locked: lockedTeam))
        #expect(output.status == "on")
        #expect(output.detail == nil)
        #expect(output.imported == [visible.rawValue.uuidString])
        #expect(output.removed == [])
        #expect(output.exported == [visible.rawValue.uuidString])
        #expect(output.conflicts == [.init(team: visibleTeam.rawValue, reason: "extra_workspaces")])

        let data = try JSONEncoder().encode(output)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["conflicts", "exported", "imported", "removed", "status", "updated"])
        #expect(object["detail"] == nil)

        let off = try await AccountsSyncRequest().run(in: context(
            report: SyncReport(status: .off, detail: SyncReport.offDetail), locked: lockedTeam))
        #expect(off.status == "off")
        #expect(off.detail == SyncReport.offDetail)
        let unavailable = try await AccountsSyncRequest().run(in: context(
            report: .unavailable(SyncReport.noEntitlementDetail), locked: lockedTeam))
        #expect(unavailable.status == "unavailable")
        #expect(unavailable.detail == SyncReport.noEntitlementDetail)
    }

    @Test func doctorSyncCheckFollowsAccountsAndStaysOk() async throws {
        let record = AccountRecord(id: AccountID(), teams: [
            .init(id: TeamID("T0123ABCD")!, name: "GIF Monger", url: URL(string: "https://gif.slack.com/")!,
                  user: UserID("U0123ABCD")!, userName: "ada"),
        ], state: .active, addedAt: Date())
        let on = try await doctor(accounts: [record], sync: SyncReport(status: .on, syncedAccountIDs: [record.id]))
        let names = on.checks.map(\.name)
        #expect(names.prefix(4) == ["helper", "safe_mode", "accounts", "sync"])
        let sync = try #require(on.checks.first { $0.name == "sync" })
        #expect(sync.ok)
        #expect(sync.detail == "on, 1 account synced")

        let off = try await doctor(accounts: [], sync: SyncReport(status: .off, detail: SyncReport.offDetail))
        #expect(off.checks.first { $0.name == "sync" }?.detail == "off")
        let missing = try await doctor(accounts: [], sync: .unavailable(SyncReport.keychainUnavailableDetail))
        let unavailable = try #require(missing.checks.first { $0.name == "sync" })
        #expect(unavailable.ok)
        #expect(unavailable.detail == "unavailable: \(SyncReport.keychainUnavailableDetail)")
    }

    private func doctor(accounts: [AccountRecord], sync: SyncReport) async throws -> DoctorRequest.Output {
        let context = OperationContext(
            deadline: Date().addingTimeInterval(5), config: nil, helperVersion: "2.5.0",
            accounts: { accounts },
            api: { _ in throw RemoteError.sessionUnavailable },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in }),
            warn: { _ in },
            syncStatus: { sync })
        do {
            return try await DoctorRequest().run(in: context)
        } catch let failure as OperationFailure<DoctorRequest.Output> {
            return failure.result
        }
    }

    private func context(report: SyncReport, locked: TeamID) -> OperationContext {
        OperationContext(
            deadline: Date().addingTimeInterval(5), config: nil, helperVersion: "2.5.0",
            accounts: { [] },
            policy: { AccessPolicy(workspaces: [locked: .init(access: .locked)]) },
            api: { _ in throw RemoteError.sessionUnavailable },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in }),
            warn: { _ in },
            syncNow: { report })
    }
}
