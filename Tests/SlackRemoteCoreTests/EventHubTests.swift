import Foundation
import SlackRemoteCore
@testable import SlackRemoteWeb
import Testing

@MainActor
struct EventHubTests {
    @Test func slowSubscriberGetsAnOverflowGapBeforeItsNextEvent() async throws {
        let team = TeamID("T012345678")!
        let socket = FakeEventSocket()
        socket.feed(#"{"type":"hello"}"#)
        var opens = 0
        let hub = EventHub(connect: { _ in URL(string: "wss://example.slack.com/")! }, idleTime: .zero) { _, _ in
            opens += 1
            return socket
        }
        let slow = try await hub.subscribe(team)
        defer { slow.cancel() }
        for index in 0...1_000 { socket.feed(message(index)) }
        await socket.flush()

        let fresh = try await hub.subscribe(team)
        defer { fresh.cancel() }
        #expect(opens == 1)
        var oldItems = slow.items.makeAsyncIterator()
        var freshItems = fresh.items.makeAsyncIterator()
        try await expectEvent(oldItems.next(), index: 0)
        try await expectEvent(oldItems.next(), index: 1)

        socket.feed(message(1_001))
        await socket.flush()
        try await expectEvent(freshItems.next(), index: 1_001)
        for index in 2..<1_000 { try await expectEvent(oldItems.next(), index: index) }
        guard case .gap(.overflow, let since) = try await oldItems.next() else {
            Issue.record("Expected an overflow gap")
            return
        }
        #expect(since == timestamp(999))
        try await expectEvent(oldItems.next(), index: 1_001)
    }

    @Test func reconnectsOnGoodbyeAndDeliversOneGap() async throws {
        let team = TeamID("T012345678")!
        let first = FakeEventSocket()
        first.feed(#"{"type":"hello"}"#)
        let second = FakeEventSocket()
        second.feed(#"{"type":"hello"}"#)
        second.feed(message(2))
        var opens = 0
        let hub = EventHub(connect: { _ in URL(string: "wss://example.slack.com/")! }, idleTime: .zero) { _, _ in
            opens += 1
            return opens == 1 ? first : second
        }
        let listener = try await hub.subscribe(team)
        defer { listener.cancel() }
        var items = listener.items.makeAsyncIterator()
        first.feed(message(1))
        first.feed(#"{"type":"goodbye"}"#)
        try await expectEvent(items.next(), index: 1)
        guard case .gap(.reconnect, let since) = try await items.next() else {
            Issue.record("Expected a reconnect gap")
            return
        }
        #expect(since == timestamp(1))
        try await expectEvent(items.next(), index: 2)
        #expect(opens == 2)
    }

    private func expectEvent(_ item: StreamItem?, index: Int) throws {
        guard case .event(.change(let event)) = item else {
            Issue.record("Expected event \(index)")
            return
        }
        #expect(event.ts == timestamp(index))
    }

    private func timestamp(_ index: Int) -> String { String(format: "1700000000.%06d", index) }

    private func message(_ index: Int) -> String {
        """
        {"type":"message","channel":"C012345678","ts":"\(timestamp(index))","text":"Test"}
        """
    }
}

@MainActor
private final class FakeEventSocket: EventSocket {
    private var frames: [Data] = []
    private var pendingRead: CheckedContinuation<Data, Error>?
    private var drained: CheckedContinuation<Void, Never>?
    private var closed = false

    func feed(_ json: String) {
        let frame = Data(json.utf8)
        if let pendingRead {
            self.pendingRead = nil
            pendingRead.resume(returning: frame)
        } else {
            frames.append(frame)
        }
    }

    /// Wait until the hub has handled the preceding frames and started its next read.
    func flush() async {
        if pendingRead != nil || closed { return }
        await withCheckedContinuation { drained = $0 }
    }

    func receive() async throws -> Data {
        if closed { throw CancellationError() }
        if !frames.isEmpty { return frames.removeFirst() }
        drained?.resume()
        drained = nil
        return try await withCheckedThrowingContinuation { pendingRead = $0 }
    }

    func ping(_ id: Int) async throws {}

    func close() {
        closed = true
        pendingRead?.resume(throwing: CancellationError())
        pendingRead = nil
        drained?.resume()
        drained = nil
    }
}
