import Foundation
import os
@testable import SlackRemoteCore
import Testing

struct WatchTests {
    private let team = TeamID("T012345678")!
    private let otherTeam = TeamID("T987654321")!
    private let viewer = UserID("U012345678")!
    private let channel = ConversationID("C012345678")!
    private let ts = "1700000000.000001"
    private let root = "1700000000.000000"

    private func decode(_ json: String) -> SlackEvent? { SlackEvent.decode(Data(json.utf8)) }

    private func message(user: String = "U012345678", text: String = "deploy failed", extra: String = "") -> String {
        """
        {"type":"message","team":"\(otherTeam.rawValue)","channel":"\(channel.rawValue)","user":"\(user)","ts":"\(ts)","text":"\(text)"\(extra)}
        """
    }

    private func edit(previousText: String = "deploy failed") -> String {
        """
        {"type":"message","subtype":"message_changed","hidden":true,"channel":"\(channel.rawValue)","ts":"1700000001.000000","message":{"ts":"\(ts)","thread_ts":"\(root)","text":"deploy fixed"},"previous_message":{"ts":"\(ts)","text":"\(previousText)"}}
        """
    }

    private var deletion: String {
        """
        {"type":"message","subtype":"message_deleted","hidden":true,"channel":"\(channel.rawValue)","deleted_ts":"\(ts)","previous_message":{"ts":"\(ts)","thread_ts":"\(root)"}}
        """
    }

    private func reaction(type: String = "reaction_added", itemType: String = "message", itemTs: String? = nil) -> String {
        """
        {"type":"\(type)","user":"\(viewer.rawValue)","reaction":"wave","item":{"type":"\(itemType)","channel":"\(channel.rawValue)","ts":"\(itemTs ?? root)"}}
        """
    }

    private func workspace(named: Bool = true, kind: ChannelsResult.Row.Kind? = .channel,
                           team: TeamID? = nil) -> WatchWorkspace {
        WatchWorkspace(team: team ?? self.team, user: viewer, userName: "Juan",
                       namedConversations: named ? [channel] : [],
                       conversations: kind.map { [channel: .init(kind: $0, name: nil, directUser: nil)] } ?? [:])
    }

    private func change(_ json: String) throws -> SlackEvent.Change {
        guard case .change(let change) = decode(json) else { throw FixtureError.expectedChange }
        return change
    }

    private enum FixtureError: Error { case expectedChange }

    @Test func decodesControlFrames() {
        guard case .hello = decode(#"{"type":"hello"}"#),
              case .goodbye = decode(#"{"type":"goodbye"}"#),
              case .pong = decode(#"{"type":"pong","reply_to":1}"#) else {
            Issue.record("Expected hello, goodbye and pong")
            return
        }
    }

    @Test(arguments: [nil, "thread_broadcast", "bot_message", "file_share", "me_message"] as [String?])
    func decodesMessageSubtypes(_ subtype: String?) throws {
        let event = try change(message(extra: subtype.map { ",\"subtype\":\"\($0)\"" } ?? ""))
        #expect(event.kind == .message)
        #expect(event.ts == ts)
        #expect(event.user == viewer.rawValue)
        #expect(event.text == "deploy failed")
    }

    @Test func decodesEditsAndDeletesUsingMessageTimestamps() throws {
        let edited = try change(edit())
        #expect(edited.kind == .edit)
        #expect(edited.ts == ts)
        #expect(edited.threadTs == root)
        #expect(edited.text == "deploy fixed")
        let deleted = try change(deletion)
        #expect(deleted.kind == .delete)
        #expect(deleted.ts == ts)
        #expect(deleted.threadTs == root)
    }

    @Test func decodesReactionsToMessages() throws {
        let added = try change(reaction())
        let removed = try change(reaction(type: "reaction_removed"))
        guard case .reaction(.added, "wave", _) = added.detail,
              case .reaction(.removed, "wave", _) = removed.detail else {
            Issue.record("Expected both reaction actions")
            return
        }
        #expect(added.ts == root)
        #expect(removed.user == viewer.rawValue)
        #expect(decode(reaction(itemType: "file")) == nil)
    }

    @Test func dropsOtherRTMFrames() {
        #expect(decode(edit(previousText: "deploy fixed")) == nil)
        #expect(decode(message(extra: #","subtype":"message_replied","hidden":true"#)) == nil)
        #expect(decode(#"{"type":"presence_change","user":42}"#) == nil)
        #expect(decode(#"{"type":"error","error":{"msg":"ignored"}}"#) == nil)
    }

    @Test func matchesAnySelectedScopeInItsWorkspace() throws {
        let plain = try #require(decode(message()))
        let mention = try #require(decode(message(text: "hello <@\(viewer.rawValue)>")))
        let labeled = try #require(decode(message(text: "hello <@\(viewer.rawValue)|Juan>")))
        #expect(WatchFilter().matches(plain, in: workspace()))
        #expect(!WatchFilter().matches(plain, in: workspace(named: false)))
        #expect(WatchFilter(all: true).matches(plain, in: workspace(named: false, team: otherTeam)))
        #expect(!WatchFilter(team: team, all: true).matches(plain, in: workspace(named: false, team: otherTeam)))
        #expect(WatchFilter(mentions: true).matches(mention, in: workspace(named: false)))
        #expect(WatchFilter(mentions: true).matches(labeled, in: workspace(named: false)))
        #expect(!WatchFilter(mentions: true).matches(plain, in: workspace(named: false)))
        #expect(WatchFilter(team: team, mentions: true).matches(plain, in: workspace(team: otherTeam)))

        let dmFilter = WatchFilter(dm: true, mentions: true)
        for kind: ChannelsResult.Row.Kind in [.dm, .selfDM, .groupDM] {
            #expect(dmFilter.matches(plain, in: workspace(named: false, kind: kind)))
        }
        #expect(!dmFilter.matches(plain, in: workspace(named: false, kind: .privateChannel)))
        #expect(dmFilter.matches(mention, in: workspace(named: false, kind: .channel)))
    }

    @Test func matchesThreadRepliesAndReactionsOnTheParent() throws {
        let filter = WatchFilter(thread: root, events: [.message, .edit, .delete, .reaction])
        let reply = try #require(decode(message(extra: ",\"thread_ts\":\"\(root)\"")))
        let unrelated = try #require(decode(message()))
        let parent = try #require(decode(message(extra: ",\"thread_ts\":\"\(root)\"").replacingOccurrences(of: ts, with: root)))
        let parentReaction = try #require(decode(reaction()))
        let replyReaction = try #require(decode(reaction(itemTs: ts)))
        let deleted = try #require(decode(deletion))
        #expect(filter.matches(reply, in: workspace()))
        #expect(filter.matches(parentReaction, in: workspace()))
        #expect(filter.matches(deleted, in: workspace()))
        #expect(!filter.matches(parent, in: workspace()))
        #expect(!filter.matches(unrelated, in: workspace()))
        #expect(!filter.matches(replyReaction, in: workspace()))
    }

    @Test func appliesEventAuthorTextAndCliFilters() throws {
        let selfPost = try #require(decode(message()))
        let bot = try #require(decode(message(user: "U987654321", extra: #","bot_id":"B012345678""#)))
        let edited = try #require(decode(edit()))
        let deleted = try #require(decode(deletion))
        #expect(WatchFilter(from: ["me"]).matches(selfPost, in: workspace()))
        #expect(!WatchFilter(from: ["me"]).matches(bot, in: workspace()))
        #expect(WatchFilter(from: ["U987654321"]).matches(bot, in: workspace()))
        #expect(WatchFilter(from: ["bogus", "B012345678"]).matches(bot, in: workspace()))
        #expect(!WatchFilter(ignoreSelf: true).matches(selfPost, in: workspace()))
        #expect(WatchFilter(ignoreSelf: true).matches(bot, in: workspace()))
        #expect(!WatchFilter().matches(selfPost, in: workspace(), fromCli: true))
        #expect(WatchFilter(includeCliPosts: true).matches(selfPost, in: workspace(), fromCli: true))
        #expect(!WatchFilter().matches(edited, in: workspace()))
        #expect(!WatchFilter(pattern: "DEPLOY").matches(selfPost, in: workspace()))
        let regex = WatchFilter(pattern: "(?i)DEPLOY", events: [.message, .edit, .delete])
        #expect(regex.matches(selfPost, in: workspace()))
        #expect(regex.matches(edited, in: workspace()))
        #expect(!regex.matches(deleted, in: workspace()))
    }

    @Test func preservesOutputKeyOrderAndNulls() throws {
        let sample = WatchEvent(try change(message()), in: workspace(), kind: .channel,
                                conversationName: nil, userName: nil, fromCli: false)
        let expected = #"{"type":"message","team":"T012345678","conversation":"C012345678","conversationKind":"channel","conversationName":null,"ts":"1700000000.000001","threadTs":null,"user":"U012345678","userName":null,"botId":null,"subtype":null,"text":"deploy failed","files":[],"fromSelf":true,"fromCli":false,"mentionsSelf":false,"backfill":false}"#
        #expect(String(decoding: try sample.line(), as: UTF8.self) == expected + "\n")
        let gap = WatchEvent(team: team, reason: .overflow, since: nil)
        #expect(String(decoding: try gap.line(), as: UTF8.self) == #"{"type":"gap","team":"T012345678","reason":"overflow","since":null}"# + "\n")

        let samples = [
            (edit(), #"{"type":"edit","team":"T012345678","conversation":"C012345678","conversationKind":"channel","conversationName":"ops","ts":"1700000000.000001","threadTs":"1700000000.000000","user":null,"userName":null,"text":"deploy fixed","previousText":"deploy failed","fromSelf":false,"fromCli":false,"mentionsSelf":false}"#),
            (deletion, #"{"type":"delete","team":"T012345678","conversation":"C012345678","conversationKind":"channel","conversationName":"ops","ts":"1700000000.000001","threadTs":"1700000000.000000"}"#),
            (reaction(), #"{"type":"reaction","team":"T012345678","conversation":"C012345678","conversationKind":"channel","conversationName":"ops","action":"added","reaction":"wave","itemTs":"1700000000.000000","user":"U012345678","userName":null,"fromSelf":true}"#),
        ]
        for (json, expected) in samples {
            let event = WatchEvent(try change(json), in: workspace(), kind: .channel,
                                   conversationName: "ops", userName: nil, fromCli: false)
            #expect(String(decoding: try event.line(), as: UTF8.self) == expected + "\n")
        }
    }

    @Test func includesFromCliForTrackedDeletes() throws {
        let event = WatchEvent(try change(deletion), in: workspace(), kind: .channel,
                               conversationName: "ops", userName: nil, fromCli: true)
        let expected = #"{"type":"delete","team":"T012345678","conversation":"C012345678","conversationKind":"channel","conversationName":"ops","ts":"1700000000.000001","threadTs":"1700000000.000000","fromCli":true}"#
        #expect(String(decoding: try event.line(), as: UTF8.self) == expected + "\n")
    }

    @Test func dropsEventsInBlockedConversationsAndDeniesBlockedTargets() async throws {
        let allowed = channel
        let blocked = ConversationID("C099999999")!
        let livePolicy = OSAllocatedUnfairLock(initialState: AccessPolicy(workspaces: [
            team: .init(access: .full, conversations: [blocked: .init(access: .blocked)]),
        ]))
        let deadline = Date().addingTimeInterval(10)
        let transport = SlackAPITests.StubTransport([
            .success(.init(status: 200, body: Data(
                #"{"ok":true,"channel":{"id":"\#(allowed.rawValue)","name":"ops","is_channel":true}}"#.utf8
            ))),
        ])
        let api = SlackAPI(team: team, user: viewer, transport: transport, deadline: deadline)
        let record = AccountRecord(id: AccountID(), teams: [
            .init(id: team, name: "Acme", url: URL(string: "https://acme.slack.com")!, user: viewer, userName: "Juan"),
        ], state: .active, addedAt: Date())

        // Explicit target in a blocked conversation fails during prepare before calling Slack.
        let blockedTarget = WatchFilter(targets: [.explicit(Destination(team: team, conversation: blocked))])
        let deniedContext = OperationContext(deadline: deadline, config: nil, helperVersion: "test",
                                             accounts: { [record] }, policy: { livePolicy.withLock { $0 } },
                                             api: { _ in api }, emit: { _ in },
                                             ui: .init(add: { _, _ in nil }, remove: { _ in }), warn: { _ in })
        await #expect(throws: RemoteError.policyDenied(reason: .conversationBlocked, team: team,
                                                       conversation: blocked)) {
            _ = try await WatchRequest(filter: blockedTarget, count: 1, duration: 2).run(in: deniedContext)
        }
        #expect(await transport.requests.isEmpty)

        // Broad watch drops events in blocked conversations and emits only allowed ones.
        let (items, source) = AsyncThrowingStream<StreamItem, Error>.makeStream()
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let blockedEvent = #"{"type":"message","channel":"\#(blocked.rawValue)","user":"\#(viewer.rawValue)","ts":"1700000000.000001","text":"secret"}"#
        let allowedEvent = #"{"type":"message","channel":"\#(allowed.rawValue)","user":"\#(viewer.rawValue)","ts":"1700000000.000002","text":"visible"}"#
        let context = OperationContext(
            deadline: deadline, config: nil, helperVersion: "test",
            accounts: { [record] },
            policy: { livePolicy.withLock { $0 } },
            api: { _ in api },
            watch: { _ in
                source.yield(.event(SlackEvent.decode(Data(blockedEvent.utf8))!))
                source.yield(.event(SlackEvent.decode(Data(allowedEvent.utf8))!))
                return EventSubscription(items: items, cancel: { source.finish() })
            },
            emit: { bytes in lines.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) } },
            ui: .init(add: { _, _ in nil }, remove: { _ in }),
            warn: { _ in }
        )

        let summary = try await WatchRequest(filter: .init(all: true), count: 1, duration: 2).run(in: context)
        #expect(summary.matched == 1)
        let emitted = lines.withLock { $0 }
        #expect(emitted.count == 1)
        #expect(emitted[0].contains(allowed.rawValue))
        #expect(!emitted[0].contains(blocked.rawValue))
    }
}
