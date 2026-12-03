import Foundation

/// Recent confirmed posts and the CLI writes that may produce RTM events before their receipts.
public actor SentMessages {
    private struct Post: Equatable {
        let destination: Destination
        let ts: String
    }

    private struct Waiter {
        let ts: String
        let continuation: AsyncStream<Void>.Continuation
    }

    private var recent: [Post] = []
    private var inFlight: [Destination: Int] = [:]
    private var waiters: [Destination: [UUID: Waiter]] = [:]

    public init() {}

    func track<Result: Sendable>(_ destination: Destination,
                                 _ post: @Sendable () async throws -> (Result, String?)) async rethrows -> Result {
        inFlight[destination, default: 0] += 1
        defer {
            if let count = inFlight[destination], count > 1 {
                inFlight[destination] = count - 1
            } else {
                inFlight[destination] = nil
                waiters.removeValue(forKey: destination)?.values.forEach { $0.continuation.finish() }
            }
        }
        let (result, ts) = try await post()
        if let ts { record(destination, ts: ts) }
        return result
    }

    private func record(_ destination: Destination, ts: String) {
        recent.append(Post(destination: destination, ts: ts))
        if recent.count > 500 { recent.removeFirst() }
        if let pending = waiters[destination] {
            for waiter in pending.values where waiter.ts == ts {
                waiter.continuation.finish()
            }
        }
    }

    func contains(_ destination: Destination, ts: String, waitForInFlight: Bool) async -> Bool {
        let post = Post(destination: destination, ts: ts)
        if recent.contains(post) { return true }
        guard waitForInFlight, inFlight[destination] != nil else { return false }
        let id = UUID()
        let (updates, continuation) = AsyncStream<Void>.makeStream()
        waiters[destination, default: [:]][id] = Waiter(ts: ts, continuation: continuation)
        let timer = Task {
            try await Task.sleep(for: .seconds(1))
            continuation.finish()
        }
        defer {
            timer.cancel()
            waiters[destination]?.removeValue(forKey: id)
            if waiters[destination]?.isEmpty == true { waiters[destination] = nil }
        }
        for await _ in updates {}
        return recent.contains(post)
    }
}
