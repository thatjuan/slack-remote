import Foundation
import os
@testable import SlackRemoteCore
import Testing

struct WatchResumeTests {
    private static let team = ReadCommandFixtures.team
    private static let viewer = ReadCommandFixtures.viewer
    private let first = ReadCommandFixtures.channel
    private let second = ConversationID("C00000002")!
    private let third = ConversationID("C00000003")!

    private struct Line: Decodable, Equatable {
        let type: String
        var conversation: ConversationID? = nil
        var ts: String? = nil
        var backfill: Bool? = nil
        var reason: String? = nil
        var since: String? = nil
    }

    @Test func subscribesBeforeHistoryAndDeduplicatesBufferedMessagesByConversation() async throws {
        let result = try await run(
            WatchRequest(filter: filter(first, second), since: ts(0), count: 3, duration: 2),
            conversations: [first, second],
            history: [page([1]), page([])],
            buffered: [live(1, in: first), live(1, in: second), live(2, in: first)]
        )
        #expect(result.lines == [
            .init(type: "message", conversation: first, ts: ts(1), backfill: true),
            .init(type: "message", conversation: second, ts: ts(1), backfill: false),
            .init(type: "message", conversation: first, ts: ts(2), backfill: false),
        ])
        #expect(result.requests.filter { $0.method == "conversations.history" }.map(\.params) == [
            ["channel": first.rawValue, "oldest": ts(0), "inclusive": "false", "limit": "200"],
            ["channel": second.rawValue, "oldest": ts(0), "inclusive": "false", "limit": "200"],
        ])
    }

    @Test func countsBackfilledRepliesAndAppliesTheSameFilters() async throws {
        let result = try await run(
            WatchRequest(filter: filter(first, thread: ts(1), pattern: "keep"), since: ts(1), count: 1, duration: 2),
            conversations: [first],
            history: [page([1, 2], thread: 1, text: "skip", cursor: "next"), page([3], thread: 1, text: "keep")],
            buffered: []
        )
        #expect(result.lines == [.init(type: "message", conversation: first, ts: ts(3), backfill: true)])
        let replies = result.requests.filter { $0.method == "conversations.replies" }
        #expect(replies.count == 2)
        #expect(replies.first?.params["oldest"] == ts(1))
        #expect(replies.first?.params["ts"] == ts(1))
        #expect(replies.last?.params["cursor"] == "next")
    }

    @Test(arguments: [(false, 1000), (false, 1003), (true, 1003)])
    func replaysOnlyTheNewestThousand(_ threaded: Bool, _ total: Int) async throws {
        let ordered = threaded ? Array(1...total) : Array((1...total).reversed())
        let pages = stride(from: 0, to: total, by: 200).map { start in
            let end = min(start + 200, total)
            return page(Array(ordered[start..<end]), thread: threaded ? 0 : nil, cursor: end < total ? "\(end)" : nil)
        }
        let result = try await run(
            WatchRequest(filter: filter(first, thread: threaded ? ts(0) : nil), since: ts(0), count: 1000, duration: 3),
            conversations: [first], history: pages, buffered: []
        )
        if total > 1000 {
            #expect(result.lines.first == .init(type: "gap", reason: "backfill_limit", since: ts(0)))
        } else {
            #expect(result.lines.count == 1000)
        }
        let messages = result.lines.filter { $0.type == "message" }
        #expect(messages.map(\.ts) == ((total - 999)...total).map { ts($0) })
        #expect(messages.allSatisfy { $0.backfill == true })
    }

    @Test(arguments: [GapReason.reconnect, .overflow])
    func recoversGapsWithASeparateCheckpointForEachConversation(_ reason: GapReason) async throws {
        let now = Date()
        let result = try await run(
            WatchRequest(filter: filter(first, second, third), count: 5, duration: 2),
            conversations: [first, second, third],
            history: [page([4]), page([3]), page([])],
            buffered: [live(1, in: first), live(2, in: second), .gap(reason: reason, since: ts(9)),
                       live(3, in: second), live(5, in: third)]
        )
        #expect(result.lines.map(\.ts) == (1...5).map { ts($0) })
        #expect(result.lines.map(\.backfill) == [false, false, true, true, false])
        let bounds = result.requests.filter { $0.method == "conversations.history" }.map { $0.params["oldest"] }
        #expect(bounds.prefix(2) == [ts(1), ts(2)])
        let timestamp = try #require(bounds.last ?? nil)
        let fallback = try #require(Double(timestamp))
        #expect(abs(fallback - now.timeIntervalSince1970) < 1)
    }

    @Test func broadScopesStillReportGapsWithoutReadingHistory() async throws {
        let result = try await run(
            WatchRequest(filter: .init(all: true), count: 1, duration: 2),
            conversations: [first], history: [],
            buffered: [.gap(reason: .reconnect, since: nil), live(1, in: first)]
        )
        #expect(result.lines.first == .init(type: "gap", reason: "reconnect"))
        #expect(result.requests.map(\.method) == ["conversations.info"])
    }

    private func filter(_ conversations: ConversationID..., thread: String? = nil, pattern: String? = nil) -> WatchFilter {
        WatchFilter(targets: conversations.map { .explicit(Destination(team: Self.team, conversation: $0)) },
                    thread: thread, pattern: pattern)
    }

    private func run(_ request: WatchRequest, conversations: [ConversationID], history: [String], buffered: [StreamItem])
        async throws -> (lines: [Line], requests: [SlackAPITests.StubTransport.Request]) {
        // The API stub refuses history calls made before the output stream is subscribed.
        actor SubscribedTransport: SlackTransport {
            let info: [String: String]
            var history: [String]
            var subscribed = false
            private(set) var requests: [SlackAPITests.StubTransport.Request] = []

            init(info: [String: String], history: [String]) {
                self.info = info
                self.history = history
            }
            func subscribe() { subscribed = true }
            func post(team: TeamID, method: String, params: [String: String]) throws -> TransportResponse {
                requests.append(.init(team: team, method: method, params: params))
                let json: String
                if method == "conversations.info", let channel = params["channel"], let response = info[channel] {
                    json = response
                } else {
                    guard subscribed, !history.isEmpty else { throw TransportFailure.notSent }
                    json = history.removeFirst()
                }
                return TransportResponse(status: 200, body: Data(json.utf8))
            }
        }

        let info = Dictionary(uniqueKeysWithValues: conversations.map { ($0.rawValue, info($0)) })
        let transport = SubscribedTransport(info: info, history: history)
        let deadline = Date().addingTimeInterval(10)
        let api = SlackAPI(team: Self.team, user: Self.viewer, transport: transport, deadline: deadline)
        let (items, source) = AsyncThrowingStream<StreamItem, Error>.makeStream()
        let output = OSAllocatedUnfairLock(initialState: [Line]())
        let context = OperationContext(deadline: deadline, config: nil, helperVersion: "test", accounts: {
            [.init(id: AccountID(), teams: [
                .init(id: Self.team, name: "Example", url: URL(string: "https://example.slack.com")!,
                      user: Self.viewer, userName: "Viewer")
            ], state: .active, addedAt: Date())]
        }, api: { _ in api }, watch: { _ in
            await transport.subscribe()
            for item in buffered { source.yield(item) }
            return EventSubscription(items: items, cancel: { source.finish() })
        }, emit: { bytes in
            let line = try JSONDecoder().decode(Line.self, from: bytes)
            output.withLock { $0.append(line) }
        }, ui: .init(add: { _, _ in nil }, remove: { _ in }), warn: { _ in })
        let summary = try await request.run(in: context)
        #expect(summary.matched == request.count)
        return (output.withLock { $0 }, await transport.requests)
    }

    private func ts(_ value: Int) -> String { String(format: "1700000000.%06d", value) }

    private func live(_ value: Int, in conversation: ConversationID) -> StreamItem {
        let json = #"{"type":"message","channel":"\#(conversation.rawValue)","ts":"\#(ts(value))","text":"live"}"#
        return .event(SlackEvent.decode(Data(json.utf8))!)
    }

    private func info(_ conversation: ConversationID) -> String {
        #"{"ok":true,"channel":{"id":"\#(conversation.rawValue)","name":"example","is_channel":true}}"#
    }

    private func page(_ values: [Int], thread: Int? = nil, text: String = "history", cursor: String? = nil) -> String {
        let threadField = thread.map { #","thread_ts":"\#(ts($0))""# } ?? ""
        let messages = values.map { #"{"ts":"\#(ts($0))","user":"\#(Self.viewer.rawValue)","text":"\#(text)"\#(threadField)}"# }
        let metadata = cursor.map { #","response_metadata":{"next_cursor":"\#($0)"}"# } ?? ""
        return #"{"ok":true,"messages":[\#(messages.joined(separator: ","))]\#(metadata)}"#
    }
}
