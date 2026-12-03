import Foundation
import os
import SlackRemoteCore

/// Shares one RTM connection among all watchers of a workspace.
@MainActor
public final class EventHub {
    typealias OpenSocket = @MainActor (TeamID, URL) async throws -> any EventSocket

    private static let log = Logger(subsystem: "com.thatjuan.slack-remote.helper", category: "watch")
    private let connect: @Sendable (TeamID) async throws -> URL
    private let open: OpenSocket
    private let idleTime: Duration
    private var streams: [TeamID: WorkspaceEventStream] = [:]
    private var activity: NSObjectProtocol?
    private var openCount = 0

    public convenience init(pool: SessionPool, connect: @escaping @Sendable (TeamID) async throws -> URL) {
        self.init(connect: connect) { team, url in
            let selection = try AccountSelection.resolve(team, in: pool.records)
            let transport = WebTransport(pool: pool, accountID: selection.account.id)
            let request = try await transport.webSocketRequest(for: team, url: url)
            return URLSessionEventSocket(request: request)
        }
        pool.onRemoval = { [weak self] teams in
            for team in teams { self?.retire(team, error: .sessionUnavailable) }
        }
    }

    init(connect: @escaping @Sendable (TeamID) async throws -> URL,
         idleTime: Duration = .seconds(60), open: @escaping OpenSocket) {
        self.connect = connect
        self.idleTime = idleTime
        self.open = open
    }

    /// Waits for hello on a new connection. The returned stream survives reconnects.
    public func subscribe(_ team: TeamID) async throws -> EventSubscription {
        try Task.checkCancellation()
        let workspace: WorkspaceEventStream
        if let current = streams[team] {
            workspace = current
        } else {
            workspace = WorkspaceEventStream(connect: { [connect, open] in
                let url = try await connect(team)
                try Task.checkCancellation()
                return try await open(team, url)
            }, idleTime: idleTime, socketChanged: { [weak self] delta in
                guard let self else { return }
                openCount += delta
                Self.log.notice("Open watch sockets: \(self.openCount, privacy: .public)")
            }, retire: { [weak self] error in self?.retire(team, error: error) })
            streams[team] = workspace
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                  reason: "slack-remote watch")
            }
        }
        return try await workspace.subscribe()
    }

    private func retire(_ team: TeamID, error: RemoteError?) {
        streams.removeValue(forKey: team)?.close(error: error)
        if streams.isEmpty, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}

@MainActor
protocol EventSocket {
    func receive() async throws -> Data
    func ping(_ id: Int) async throws
    func close()
}

@MainActor
private final class URLSessionEventSocket: EventSocket {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        task = session.webSocketTask(with: request)
        task.resume()
    }

    func receive() async throws -> Data {
        switch try await task.receive() {
        case .string(let string): return Data(string.utf8)
        case .data(let data): return data
        @unknown default: return Data()
        }
    }

    func ping(_ id: Int) async throws {
        try await task.send(.string("{\"id\":\(id),\"type\":\"ping\"}"))
    }

    func close() { session.invalidateAndCancel() }
}

@MainActor
private final class WorkspaceEventStream {
    private struct Subscriber {
        let items: AsyncThrowingStream<StreamItem, Error>.Continuation
        let ready: AsyncThrowingStream<Void, Error>.Continuation
        var overflowed = false
        var reconnectGaps = 0
        var since: String?

        mutating func flushGaps() -> Bool {
            if overflowed {
                guard case .enqueued = items.yield(.gap(reason: .overflow, since: since)) else { return false }
                overflowed = false
            }
            while reconnectGaps > 0 {
                guard case .enqueued = items.yield(.gap(reason: .reconnect, since: since)) else { return false }
                reconnectGaps -= 1
            }
            return true
        }

        mutating func deliver(_ event: SlackEvent, ts: String) {
            guard flushGaps() else { overflowed = true; return }
            switch items.yield(.event(event)) {
            case .enqueued: since = ts
            case .dropped: overflowed = true
            case .terminated: break
            @unknown default: break
            }
        }
    }

    private let connect: @MainActor () async throws -> any EventSocket
    private let idleTime: Duration
    private let socketChanged: (Int) -> Void
    private let retire: (RemoteError?) -> Void
    private var subscribers: [UUID: Subscriber] = [:]
    private var worker: Task<Void, Never>?
    private var idle: Task<Void, Error>?
    private var socket: (any EventSocket)?
    private var connected = false
    private var hadHello = false
    private var retry = 0
    private var lastReceived = ContinuousClock.now

    init(connect: @escaping @MainActor () async throws -> any EventSocket, idleTime: Duration,
         socketChanged: @escaping (Int) -> Void, retire: @escaping (RemoteError?) -> Void) {
        self.connect = connect
        self.idleTime = idleTime
        self.socketChanged = socketChanged
        self.retire = retire
    }

    func subscribe() async throws -> EventSubscription {
        idle?.cancel()
        idle = nil
        let id = UUID()
        let (items, continuation) = AsyncThrowingStream<StreamItem, Error>.makeStream(bufferingPolicy: .bufferingOldest(1_000))
        let (ready, readiness) = AsyncThrowingStream<Void, Error>.makeStream()
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.remove(id) } }
        subscribers[id] = Subscriber(items: continuation, ready: readiness)
        if worker == nil { worker = Task { [weak self] in await self?.run() } }
        do {
            if !connected {
                for try await _ in ready {}
            }
            try Task.checkCancellation()
            return EventSubscription(items: items, cancel: { continuation.finish() })
        } catch {
            continuation.finish()
            remove(id)
            throw error
        }
    }

    func close(error: RemoteError?) {
        idle?.cancel()
        worker?.cancel()
        closeSocket()
        for subscriber in subscribers.values {
            subscriber.ready.finish(throwing: error)
            subscriber.items.finish(throwing: error)
        }
        subscribers.removeAll()
    }

    private func closeSocket() {
        guard let socket else { return }
        socket.close()
        connected = false
        self.socket = nil
        socketChanged(-1)
    }

    private func remove(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil, subscribers.isEmpty else { return }
        guard connected else { retire(nil); return }
        idle = Task { [weak self, idleTime] in
            try await Task.sleep(for: idleTime, tolerance: .zero)
            self?.retire(nil)
        }
    }

    private func run() async {
        let delays: [Double] = [1, 2, 4, 8, 16, 32, 60]
        while !Task.isCancelled {
            do {
                let opened = try await connect()
                if Task.isCancelled { opened.close(); return }
                await receive(on: opened)
            } catch let error as RemoteError {
                switch error {
                case .accountSignedOut, .sessionExpired, .accountMismatch:
                    retire(error)
                    return
                case .noAccount:
                    retire(.sessionUnavailable)
                    return
                default: break
                }
            } catch {
                // Connection errors can carry the URL. Never include them in logs or replies.
            }
            guard !Task.isCancelled else { return }
            guard !subscribers.isEmpty else { retire(nil); return }
            let delay = delays[retry]
            retry = min(retry + 1, delays.count - 1)
            do { try await Task.sleep(for: .seconds(delay + Double.random(in: 0...(delay * 0.2)))) }
            catch { return }
        }
    }

    private func receive(on opened: any EventSocket) async {
        socket = opened
        socketChanged(1)
        lastReceived = .now
        let watchdog = Task { [weak self] in await self?.checkLiveness(opened) }
        let heartbeat = Task { await Self.sendPings(on: opened) }
        defer {
            watchdog.cancel()
            heartbeat.cancel()
            closeSocket()
        }
        while !Task.isCancelled {
            guard let data = try? await opened.receive(), !Task.isCancelled else { return }
            lastReceived = .now
            switch SlackEvent.decode(data) {
            case .hello:
                if !connected {
                    connected = true
                    retry = 0
                    for id in subscribers.keys {
                        if hadHello { subscribers[id]?.reconnectGaps += 1 }
                        subscribers[id]?.ready.finish()
                        _ = subscribers[id]?.flushGaps()
                    }
                    hadHello = true
                }
            case .goodbye: return
            case .change(let change) where connected:
                for id in subscribers.keys { subscribers[id]?.deliver(.change(change), ts: change.ts) }
            default:
                for id in subscribers.keys { _ = subscribers[id]?.flushGaps() }
            }
        }
    }

    private func checkLiveness(_ opened: any EventSocket) async {
        do {
            try await Task.sleep(for: .seconds(15), tolerance: .zero)
            guard connected else { opened.close(); return }
            while ContinuousClock.now < lastReceived + .seconds(75) {
                try await Task.sleep(until: lastReceived + .seconds(75), tolerance: .zero, clock: .continuous)
            }
            opened.close()
        } catch {}
    }

    private static func sendPings(on socket: any EventSocket) async {
        var id = 1
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(30), tolerance: .zero)
                try await socket.ping(id)
                id += 1
            }
        } catch {
            if !Task.isCancelled { socket.close() }
        }
    }
}
