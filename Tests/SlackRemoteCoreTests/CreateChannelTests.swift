import ArgumentParser
import Foundation
@testable import SlackRemoteCore
@testable import slack_remote
import Testing

struct CreateChannelTests {
    private typealias StubTransport = SlackAPITests.StubTransport
    private static let team = TeamID("T00000001")!
    private static let user = UserID("U00000001")!
    private static let channel = ConversationID("C00000001")!
    private static let name = "incident_42-ops"

    private func context(
        _ transport: StubTransport,
        access: AccessPolicy.WorkspaceAccess = .full,
        restrictWrites: Bool = false,
        user: UserID = Self.user,
        approve: (@Sendable (ApprovalRequest) async throws -> Date)? = nil,
        approvalDeadline: Date? = nil
    ) -> OperationContext {
        var config = Config()
        config.restrictWritesToDestinations = restrictWrites
        let policy = AccessPolicy(workspaces: [Self.team: .init(access: access)])
        let deadline = Date().addingTimeInterval(10)
        let record = AccountRecord(id: AccountID(), teams: [
            .init(id: Self.team, name: "Acme", url: URL(string: "https://acme.slack.com")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())
        let makeAPI: @Sendable (TeamID?, Date) -> SlackAPI = { team, until in
            #expect(team == Self.team)
            return SlackAPI(team: Self.team, user: user, transport: transport, deadline: until,
                            gate: SlackAPI.policyGate(team: Self.team, policy: { policy }))
        }
        let apiUntil: @Sendable (TeamID?, Date) -> SlackAPI = { team, until in
            if let approvalDeadline {
                #expect(until == approvalDeadline)
            }
            return makeAPI(team, until)
        }
        return OperationContext(deadline: deadline, config: config, helperVersion: "2.0.0",
                                accounts: { [record] }, policy: { policy }, approve: approve,
                                api: { makeAPI($0, deadline) }, apiUntil: apiUntil,
                                ui: AccountUI(add: { _, _ in nil }, remove: { _ in }), warn: { _ in })
    }

    private func response(_ json: String) -> Result<TransportResponse, TransportFailure> {
        .success(.init(status: 200, body: Data(json.utf8)))
    }

    @Test func parsesRequiredWorkspaceAndChannelFlags() throws {
        let command = try CreateChannel.parse([
            "--team", Self.team.rawValue, "--name", Self.name, "--private", "--dry-run", "--timeout", "30",
        ])
        #expect(command.team == Self.team)
        #expect(command.name == Self.name)
        #expect(command.isPrivate && command.dryRun)
        #expect(command.options.timeout == 30)
        #expect(throws: (any Error).self) { try CreateChannel.parse(["--name", Self.name]) }
    }

    @Test(arguments: [false, true])
    func createsChannelUsingSlackReceipt(isPrivate: Bool) async throws {
        let slackName = "incident-42"
        let transport = StubTransport([
            response(#"{"ok":true,"channel":{"id":"C00000001","name":"\#(slackName)","is_private":\#(isPrivate)}}"#),
        ])
        let approvalDeadline = Date().addingTimeInterval(20)
        let context = context(transport, approve: { approval in
            let visibility = isPrivate ? "private" : "public"
            #expect(approval == ApprovalRequest(command: "create-channel", team: Self.team, teamName: "Acme",
                                               userName: "Ada", summary: "create \(visibility) channel #\(Self.name)"))
            #expect(await transport.requests.isEmpty)
            return approvalDeadline
        }, approvalDeadline: approvalDeadline)
        let request = CreateChannelRequest(team: Self.team, name: Self.name, isPrivate: isPrivate)
        let result = try await request.run(in: context)
        guard case .completed(let receipt) = result else {
            Issue.record("Expected a creation receipt")
            return
        }
        #expect(await transport.requests == [
            .init(team: Self.team, method: "conversations.create",
                  params: ["name": Self.name, "is_private": String(isPrivate)]),
        ])
        #expect(receipt.team == Self.team)
        #expect(receipt.conversation == Self.channel)
        #expect(receipt.name == slackName)
        #expect(receipt.private == isPrivate)
        #expect(receipt.created)
        let destination = Destination(team: Self.team, conversation: Self.channel)
        #expect(await context.conversations.cachedName(for: destination) == slackName)

        let activity = request.describe(result, config: nil)
        #expect(activity.kind == .write)
        #expect(activity.conversation == Self.channel)
        #expect(activity.conversationName == slackName)
        #expect(activity.summary == (isPrivate ? "Created private channel #\(slackName)" : "Created channel #\(slackName)"))
        let json = try #require(activity.resultJSON)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(fields["private"] as? Bool == isPrivate)
    }

    @Test(arguments: ["#ops", "Ops", "has space", "b\u{0301}", "", String(repeating: "a", count: 81)])
    func rejectsInvalidNameBeforeContactingSlack(name: String) async {
        let transport = StubTransport([])
        await #expect(throws: RemoteError.unsafeText(reason: "invalid_channel_name")) {
            try await CreateChannelRequest(team: Self.team, name: name).run(in: context(transport))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [AccessPolicy.WorkspaceAccess.readOnly, .locked], [false, true])
    func checksWorkspacePolicyBeforeContactingSlack(access: AccessPolicy.WorkspaceAccess, dryRun: Bool) async {
        let transport = StubTransport([])
        let reason: PolicyDenial = access == .locked ? .workspaceLocked : .workspaceReadOnly
        await #expect(throws: RemoteError.policyDenied(reason: reason, team: Self.team, conversation: nil)) {
            try await CreateChannelRequest(team: Self.team, name: Self.name, dryRun: dryRun)
                .run(in: context(transport, access: access))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [false, true])
    func rejectsDestinationOnlyWritesBeforeContactingSlack(dryRun: Bool) async {
        let transport = StubTransport([])
        await #expect(throws: RemoteError.writeNotAllowed) {
            try await CreateChannelRequest(team: Self.team, name: Self.name, dryRun: dryRun)
                .run(in: context(transport, restrictWrites: true))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func dryRunSkipsApprovalAndEncodesNullConversation() async throws {
        let transport = StubTransport([])
        let context = context(transport, approve: { _ in
            Issue.record("Dry run requested approval")
            throw RemoteError.approvalDenied(reason: .denied)
        })
        let request = CreateChannelRequest(team: Self.team, name: Self.name, isPrivate: true, dryRun: true)
        let result = try await request.run(in: context)
        let data = try JSONEncoder().encode(result)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["dryRun"] as? Bool == true)
        #expect(fields["team"] as? String == Self.team.rawValue)
        #expect(fields["conversation"] is NSNull)
        #expect(fields["conversationName"] is NSNull)
        #expect(fields["account"] as? [String: String] == ["user": Self.user.rawValue, "userName": "Ada"])
        #expect(fields["plan"] as? [String] == ["create private channel #\(Self.name)"])
        #expect(request.describe(result, config: nil).summary == "Dry run: create private channel #\(Self.name)")
        #expect(await transport.requests.isEmpty)
    }

    @Test func rejectsMismatchedAccount() async {
        let transport = StubTransport([])
        await #expect(throws: RemoteError.accountMismatch) {
            try await CreateChannelRequest(team: Self.team, name: Self.name)
                .run(in: context(transport, user: UserID("U00000002")!))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func deniedApprovalSkipsCreation() async {
        let transport = StubTransport([])
        let error = RemoteError.approvalDenied(reason: .denied)
        await #expect(throws: error) {
            try await CreateChannelRequest(team: Self.team, name: Self.name)
                .run(in: context(transport, approve: { _ in throw error }))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func noResponseIsUnconfirmedAndNeverRetried() async {
        let transport = StubTransport([.failure(.noResponse)])
        await #expect(throws: RemoteError.createUnconfirmed) {
            try await CreateChannelRequest(team: Self.team, name: Self.name).run(in: context(transport))
        }
        #expect(RemoteError.createUnconfirmed.exitStatus == 17)
        #expect(await transport.requests.map(\.method) == ["conversations.create"])
    }

    @Test func preservesNameTakenError() async throws {
        let transport = StubTransport([response(#"{"ok":false,"error":"name_taken"}"#)])
        let request = CreateChannelRequest(team: Self.team, name: Self.name)
        do {
            _ = try await request.run(in: context(transport))
            Issue.record("Expected a Slack API error")
        } catch let error as RemoteError {
            #expect(error.code == "slack_api_error")
            guard case .string(let detail) = error.details?["error"] else {
                Issue.record("Expected Slack's error detail")
                return
            }
            #expect(detail == "name_taken")
        }
    }
}
