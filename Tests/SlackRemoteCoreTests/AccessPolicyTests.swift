import Foundation
@testable import SlackRemoteCore
import Testing

struct AccessPolicyTests {
    private static let teamA = TeamID("T0123ABCD")!
    private static let teamB = TeamID("T0999ZZZZ")!
    private static let channel = ConversationID("C0456EFGH")!
    private static let otherChannel = ConversationID("C0123ABCD")!
    private static let dm = ConversationID("D0123ABCD")!
    private static let group = ConversationID("G0123ABCD")!
    private static let user = UserID("U0123ABCD")!

    private actor StubTransport: SlackTransport {
        private(set) var calls: [(method: String, params: [String: String])] = []

        func post(team: TeamID, method: String, params: [String: String]) throws -> TransportResponse {
            calls.append((method, params))
            return TransportResponse(status: 200, body: Data(#"{"ok":true}"#.utf8))
        }
    }

    @Test func enforcesRuleTableAndStricterRuleWins() throws {
        var policy = AccessPolicy()

        // Default: full access allows reads and writes.
        try policy.check(.read, team: Self.teamA, conversation: Self.channel)
        try policy.check(.write, team: Self.teamA, conversation: Self.channel)

        // Read-only workspace allows reads and denies writes.
        policy.workspaces[Self.teamA] = .init(access: .readOnly, conversations: [
            Self.channel: .init(access: .blocked, name: "hr-private"),
            Self.dm: .init(access: .readOnly, name: "Ada"),
        ])
        try policy.check(.read, team: Self.teamA, conversation: Self.otherChannel)
        #expect(throws: RemoteError.policyDenied(reason: .workspaceReadOnly, team: Self.teamA, conversation: nil)) {
            try policy.check(.write, team: Self.teamA, conversation: Self.otherChannel)
        }
        // Blocked conversation inside a read-only workspace is blocked for both reads and writes.
        #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                 conversation: Self.channel)) {
            try policy.check(.read, team: Self.teamA, conversation: Self.channel)
        }
        #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                 conversation: Self.channel)) {
            try policy.check(.write, team: Self.teamA, conversation: Self.channel)
        }
        #expect(policy.isBlocked(Self.channel, in: Self.teamA))
        #expect(!policy.isBlocked(Self.otherChannel, in: Self.teamA))
        #expect(policy.isReadOnly(Self.otherChannel, in: Self.teamA))

        // Locked workspace denies both reads and writes, overriding any conversation rules.
        policy.workspaces[Self.teamB] = .init(access: .locked, conversations: [
            Self.channel: .init(access: .blocked),
            Self.dm: .init(access: .readOnly),
        ])
        #expect(policy.isLocked(Self.teamB))
        #expect(throws: RemoteError.policyDenied(reason: .workspaceLocked, team: Self.teamB, conversation: nil)) {
            try policy.check(.read, team: Self.teamB, conversation: Self.channel)
        }
        #expect(throws: RemoteError.policyDenied(reason: .workspaceLocked, team: Self.teamB, conversation: nil)) {
            try policy.check(.write, team: Self.teamB, conversation: Self.dm)
        }

        // Full workspace with per-conversation rules (DM read-only, group blocked).
        let fullPolicy = AccessPolicy(workspaces: [
            Self.teamA: .init(access: .full, conversations: [
                Self.dm: .init(access: .readOnly, name: "Ada"),
                Self.group: .init(access: .blocked, name: "private-group"),
            ]),
        ])
        try fullPolicy.check(.read, team: Self.teamA, conversation: Self.dm)
        #expect(throws: RemoteError.policyDenied(reason: .conversationReadOnly, team: Self.teamA,
                                                 conversation: Self.dm)) {
            try fullPolicy.check(.write, team: Self.teamA, conversation: Self.dm)
        }
        #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                 conversation: Self.group)) {
            try fullPolicy.check(.read, team: Self.teamA, conversation: Self.group)
        }
        #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                 conversation: Self.group)) {
            try fullPolicy.check(.write, team: Self.teamA, conversation: Self.group)
        }
    }

    @Test func jsonRoundTripAndMinimalDecoding() throws {
        let example = """
        {
          "access" : {
            "workspaces" : {
              "T0123ABCD" : {
                "access" : "read_only",
                "conversations" : {
                  "C0456EFGH" : { "access" : "blocked", "name" : "hr-private" }
                }
              },
              "T0999ZZZZ" : { "access" : "locked", "conversations" : { } }
            }
          },
          "version" : 1
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(example.utf8))
        let expected = AppSettings(version: 1, access: AccessPolicy(workspaces: [
            Self.teamA: .init(access: .readOnly, conversations: [
                Self.channel: .init(access: .blocked, name: "hr-private"),
            ]),
            Self.teamB: .init(access: .locked, conversations: [:]),
        ]))
        #expect(decoded == expected)

        let encoded = try JSONEncoder().encode(decoded)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let access = try #require(json["access"] as? [String: Any])
        let workspaces = try #require(access["workspaces"] as? [String: Any])
        #expect(Set(workspaces.keys) == ["T0123ABCD", "T0999ZZZZ"])
        #expect(try JSONDecoder().decode(AppSettings.self, from: encoded) == expected)

        let minimal = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"version":1}"#.utf8))
        #expect(minimal == AppSettings())
    }

    @Test func policyDeniedErrorShapeAndExitStatus() throws {
        let error = RemoteError.policyDenied(reason: .conversationReadOnly, team: Self.teamA,
                                             conversation: Self.otherChannel)
        #expect(error.code == "policy_denied")
        #expect(error.exitStatus == 16)
        #expect(error.message ==
                "SlackRemote's settings do not allow this action. Ask the person who uses SlackRemote to change them.")
        let data = try Envelope.failure("send", error: error, result: nil as Bool?)
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = try #require(envelope["error"] as? [String: Any])
        let details = try #require(body["details"] as? [String: String])
        #expect(body["code"] as? String == "policy_denied")
        #expect(details == [
            "reason": "conversation_read_only",
            "team": "T0123ABCD",
            "conversation": "C0123ABCD",
        ])
    }

    @Test func settingsFilePermissionsSymlinkAndMissingDefaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")

        // Missing file loads defaults.
        #expect(try AppSettings.load(from: url) == AppSettings())

        // Save and reload round-trip with 0600 file and 0700 directory.
        let saved = AppSettings(access: AccessPolicy(workspaces: [
            Self.teamA: .init(access: .readOnly, conversations: [Self.channel: .init(access: .blocked, name: "hr")]),
        ]))
        try saved.save(to: url)
        #expect(try AppSettings.load(from: url) == saved)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect(dirAttrs[.posixPermissions] as? Int == 0o700)

        // Group-readable and world-readable files fail closed.
        for mode in [0o640, 0o604] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            #expect(throws: RemoteError.configInvalid) { try AppSettings.load(from: url) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // Symlink fails to load.
        let target = dir.appendingPathComponent("real-settings.json")
        try FileManager.default.moveItem(at: url, to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(throws: RemoteError.configInvalid) { try AppSettings.load(from: url) }

        // Invalid JSON fails closed.
        try FileManager.default.removeItem(at: url)
        try Data("{not valid json".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(throws: RemoteError.configInvalid) { try AppSettings.load(from: url) }
    }

    @Test func gateBlocksDeniedCallsBeforeTransport() async {
        let policy = AccessPolicy(workspaces: [
            Self.teamA: .init(access: .readOnly, conversations: [
                Self.channel: .init(access: .blocked),
            ]),
        ])
        let transport = StubTransport()
        let api = SlackAPI(team: Self.teamA, user: Self.user, transport: transport,
                           deadline: Date().addingTimeInterval(10),
                           gate: SlackAPI.policyGate(team: Self.teamA, policy: { policy }))

        // Write method in a read-only workspace throws before transport.
        await #expect(throws: RemoteError.policyDenied(reason: .workspaceReadOnly, team: Self.teamA,
                                                       conversation: nil)) {
            _ = try await api.call("chat.postMessage", ["channel": Self.otherChannel.rawValue, "text": "hi"],
                                   as: SlackAcknowledgement.self)
        }

        // conversations.history on a blocked channel throws before transport.
        await #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                       conversation: Self.channel)) {
            _ = try await api.call("conversations.history", ["channel": Self.channel.rawValue],
                                   as: SlackAcknowledgement.self)
        }

        // Unknown method counts as a write and throws in a read-only workspace.
        await #expect(throws: RemoteError.policyDenied(reason: .workspaceReadOnly, team: Self.teamA,
                                                       conversation: nil)) {
            _ = try await api.call("future.mysteryMethod", ["channel": Self.otherChannel.rawValue],
                                   as: SlackAcknowledgement.self)
        }

        // channel_id parameter (used by files.completeUploadExternal) is also checked.
        await #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                       conversation: Self.channel)) {
            _ = try await api.call("files.completeUploadExternal", ["channel_id": Self.channel.rawValue],
                                   as: SlackAcknowledgement.self)
        }

        #expect(await transport.calls.isEmpty)
    }

    @Test func gateCatchesReadAndMembersOnBlockedConversation() async {
        let policy = AccessPolicy(workspaces: [
            Self.teamA: .init(access: .full, conversations: [
                Self.channel: .init(access: .blocked),
            ]),
        ])
        let transport = StubTransport()
        let deadline = Date().addingTimeInterval(10)
        let api = SlackAPI(team: Self.teamA, user: Self.user, transport: transport, deadline: deadline,
                           gate: SlackAPI.policyGate(team: Self.teamA, policy: { policy }))
        let context = OperationContext(deadline: deadline, config: nil, helperVersion: "test", accounts: { [] },
                                       policy: { policy }, api: { _ in api },
                                       ui: .init(add: { _, _ in nil }, remove: { _ in }), warn: { _ in })
        let destination = Destination(team: Self.teamA, conversation: Self.channel)
        let expected = RemoteError.policyDenied(reason: .conversationBlocked, team: Self.teamA,
                                                conversation: Self.channel)

        await #expect(throws: expected) {
            _ = try await ReadRequest(destination: destination).run(in: context)
        }
        await #expect(throws: expected) {
            _ = try await ReadRequest(destination: destination, thread: "1700000000.000100").run(in: context)
        }
        await #expect(throws: expected) {
            _ = try await MembersRequest(destination: destination).run(in: context)
        }
        #expect(await transport.calls.isEmpty)
    }

    @Test func removalDeniedWhenAccountContainsLockedTeam() throws {
        let policy = AccessPolicy(workspaces: [Self.teamB: .init(access: .locked)])
        let mixed = AccountRecord(id: AccountID(), teams: [
            .init(id: Self.teamA, name: "Acme", url: URL(string: "https://acme.slack.com/")!,
                  user: Self.user, userName: "Ada"),
            .init(id: Self.teamB, name: "Beta", url: URL(string: "https://beta.slack.com/")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())
        let lockedOnly = AccountRecord(id: AccountID(), teams: [
            .init(id: Self.teamB, name: "Beta", url: URL(string: "https://beta.slack.com/")!,
                  user: Self.user, userName: "Ada"),
        ], state: .active, addedAt: Date())

        // visibleAccounts removes locked teams and drops accounts with no unlocked teams left.
        let visible = policy.visibleAccounts(in: [mixed, lockedOnly])
        #expect(visible.count == 1)
        #expect(visible[0].teams.map(\.id) == [Self.teamA])

        // Removal is denied if any team in the account is locked.
        #expect(throws: RemoteError.policyDenied(reason: .workspaceLocked, team: Self.teamB, conversation: nil)) {
            try policy.checkRemoval(of: mixed)
        }
        try AccessPolicy().checkRemoval(of: mixed)
    }
}
