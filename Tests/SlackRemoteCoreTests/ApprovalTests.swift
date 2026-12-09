import Foundation
import os
@testable import SlackRemoteCore
import Testing

struct ApprovalTests {
    private static let teamA = TeamID("T0123ABCD")!
    private static let teamB = TeamID("T0999ZZZZ")!
    private static let user = UserID("U0123ABCD")!

    private actor StubTransport: SlackTransport {
        func post(team: TeamID, method: String, params: [String: String]) throws -> TransportResponse {
            if method == "auth.test" {
                let body = #"{"ok":true,"team_id":"\#(team.rawValue)","user_id":"\#(ApprovalTests.user.rawValue)"}"#
                return TransportResponse(status: 200, body: Data(body.utf8))
            }
            return TransportResponse(status: 200, body: Data(#"{"ok":true}"#.utf8))
        }
    }

    @Test(arguments: [
        (ApprovalDenial.denied, "denied"),
        (ApprovalDenial.timedOut, "timeout"),
    ])
    func approvalDeniedErrorShapeAndExitStatus(_ reason: ApprovalDenial, _ expectedDetail: String) throws {
        let error = RemoteError.approvalDenied(reason: reason)
        #expect(error.code == "approval_denied")
        #expect(error.exitStatus == 16)
        #expect(error.message == "The write was not approved in SlackRemote. Nothing was sent.")
        let data = try Envelope.failure("send", error: error, result: nil as Bool?)
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = try #require(envelope["error"] as? [String: Any])
        let details = try #require(body["details"] as? [String: String])
        #expect(body["code"] as? String == "approval_denied")
        #expect(details == ["reason": expectedDetail])
    }

    @Test func appSettingsDecodeSafeModeDefaultsAndValidateTimeout() throws {
        // Files written before #35 omit safeMode and approvalTimeout and decode with defaults.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"version":1,"access":{"workspaces":{}}}"#.utf8))
        #expect(legacy.safeMode == false)
        #expect(legacy.approvalTimeout == 300)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")

        let configured = AppSettings(safeMode: true, approvalTimeout: 600)
        try configured.save(to: url)
        #expect(try AppSettings.load(from: url) == configured)

        // Non-positive approvalTimeout fails closed.
        let invalid = AppSettings(safeMode: true, approvalTimeout: 0)
        #expect(throws: RemoteError.configInvalid) { try invalid.save(to: url) }
    }

    @Test func deniedAccountsRemoveNeverCallsUIAndChecksPolicyFirst() async throws {
        let accountID = AccountID()
        let record = AccountRecord(id: accountID, teams: [
            .init(id: Self.teamA, name: "Acme", url: URL(string: "https://acme.slack.com")!,
                  user: Self.user, userName: "Ada"),
            .init(id: Self.teamB, name: "Beta", url: URL(string: "https://beta.slack.com")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())

        // Denied removal never calls ui.remove and passes first team + combined workspace names.
        let removed = OSAllocatedUnfairLock(initialState: false)
        let captured = OSAllocatedUnfairLock<ApprovalRequest?>(initialState: nil)
        let deniedContext = OperationContext(
            deadline: Date().addingTimeInterval(10),
            config: nil,
            helperVersion: "2.0.0",
            accounts: { [record] },
            approve: { request in
                captured.withLock { $0 = request }
                throw RemoteError.approvalDenied(reason: .denied)
            },
            api: { _ in throw RemoteError.sessionUnavailable },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in removed.withLock { $0 = true } }),
            warn: { _ in }
        )
        await #expect(throws: RemoteError.approvalDenied(reason: .denied)) {
            _ = try await AccountsRemoveRequest(id: accountID).run(in: deniedContext)
        }
        #expect(!removed.withLock { $0 })
        let request = try #require(captured.withLock { $0 })
        #expect(request == ApprovalRequest(
            command: "accounts remove",
            team: Self.teamA,
            teamName: "Acme",
            userName: "Ada",
            summary: "remove account and sign out of Acme, Beta"
        ))

        // Locked workspace fails with policyDenied before asking for approval.
        let approveCalled = OSAllocatedUnfairLock(initialState: false)
        let lockedPolicy = AccessPolicy(workspaces: [Self.teamB: .init(access: .locked)])
        let lockedContext = OperationContext(
            deadline: Date().addingTimeInterval(10),
            config: nil,
            helperVersion: "2.0.0",
            accounts: { lockedPolicy.visibleAccounts(in: [record]) },
            allAccounts: { [record] },
            policy: { lockedPolicy },
            approve: { _ in
                approveCalled.withLock { $0 = true }
                return Date().addingTimeInterval(10)
            },
            api: { _ in throw RemoteError.sessionUnavailable },
            ui: AccountUI(add: { _, _ in nil }, remove: { _ in removed.withLock { $0 = true } }),
            warn: { _ in }
        )
        await #expect(throws: RemoteError.policyDenied(reason: .workspaceLocked, team: Self.teamB, conversation: nil)) {
            _ = try await AccountsRemoveRequest(id: accountID).run(in: lockedContext)
        }
        #expect(!approveCalled.withLock { $0 })
        #expect(!removed.withLock { $0 })

        // Approved removal calls ui.remove.
        let removedID = OSAllocatedUnfairLock<AccountID?>(initialState: nil)
        let approvedContext = OperationContext(
            deadline: Date().addingTimeInterval(10),
            config: nil,
            helperVersion: "2.0.0",
            accounts: { [record] },
            approve: { _ in Date().addingTimeInterval(10) },
            api: { _ in throw RemoteError.sessionUnavailable },
            ui: AccountUI(add: { _, _ in nil }, remove: { id in removedID.withLock { $0 = id } }),
            warn: { _ in }
        )
        let output = try await AccountsRemoveRequest(id: accountID).run(in: approvedContext)
        #expect(output.removed)
        #expect(removedID.withLock { $0 } == accountID)
    }

    @Test func doctorReportsSafeModeCheck() async throws {
        let record = AccountRecord(id: AccountID(), teams: [
            .init(id: Self.teamA, name: "Acme", url: URL(string: "https://acme.slack.com")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())
        let transport = StubTransport()

        func runDoctor(safeMode: SafeModeStatus) async throws -> DoctorRequest.Output {
            let deadline = Date().addingTimeInterval(10)
            let ctx = OperationContext(
                deadline: deadline,
                config: nil,
                helperVersion: "2.0.0",
                accounts: { [record] },
                safeMode: safeMode,
                api: { _ in SlackAPI(team: Self.teamA, user: Self.user, transport: transport, deadline: deadline) },
                ui: AccountUI(add: { _, _ in nil }, remove: { _ in }),
                warn: { _ in }
            )
            return try await DoctorRequest().run(in: ctx)
        }

        let off = try await runDoctor(safeMode: SafeModeStatus(enabled: false, timeout: 300))
        let offCheck = try #require(off.checks.first { $0.name == "safe_mode" })
        #expect(offCheck.ok && offCheck.detail == "off")

        let on = try await runDoctor(safeMode: SafeModeStatus(enabled: true, timeout: 300))
        let onCheck = try #require(on.checks.first { $0.name == "safe_mode" })
        #expect(onCheck.ok && onCheck.detail == "on, approval timeout 300 s")
    }
}
