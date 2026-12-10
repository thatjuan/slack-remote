import Foundation

public enum GapReason: String, Encodable, Sendable {
    case reconnect, overflow
    case backfillLimit = "backfill_limit"
}

public enum StreamItem: Sendable {
    case event(SlackEvent)
    case gap(reason: GapReason, since: String?)
}

public struct EventSubscription: Sendable {
    public let items: AsyncThrowingStream<StreamItem, Error>
    public let cancel: @Sendable () -> Void

    public init(items: AsyncThrowingStream<StreamItem, Error>, cancel: @escaping @Sendable () -> Void) {
        self.items = items
        self.cancel = cancel
    }
}

/// One compact JSON Lines record, with a fixed set of fields for each type.
struct WatchEvent: Encodable, Sendable {
    private enum Body: Sendable {
        case change(SlackEvent.Change, kind: ChannelsResult.Row.Kind?, conversationName: String?,
                    userName: String?, fromSelf: Bool, fromCli: Bool, mentionsSelf: Bool, backfill: Bool)
        case gap(GapReason, since: String?)
    }

    private let team: TeamID
    private let body: Body

    init(_ change: SlackEvent.Change, in workspace: WatchWorkspace, kind: ChannelsResult.Row.Kind?,
         conversationName: String?, userName: String?, fromCli: Bool, backfill: Bool = false) {
        team = workspace.team
        body = .change(change, kind: kind, conversationName: conversationName,
                       userName: change.isBot ? change.botName ?? userName : userName ?? change.botName,
                       fromSelf: change.user == workspace.user.rawValue, fromCli: fromCli,
                       mentionsSelf: change.mentions(workspace.user), backfill: backfill)
    }

    init(team: TeamID, reason: GapReason, since: String?) {
        self.team = team
        body = .gap(reason, since: since)
    }

    private enum Keys: String, CodingKey, CaseIterable {
        case type, team, conversation, conversationKind, conversationName, ts, threadTs
        case action, reaction, itemTs, user, userName, botId, subtype, text, previousText, files
        case fromSelf, fromCli, mentionsSelf, backfill, reason, since
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(team, forKey: .team)
        switch body {
        case .gap(let reason, let since):
            try fields.encode("gap", forKey: .type)
            try fields.encode(reason, forKey: .reason)
            try fields.encode(since, forKey: .since)
        case .change(let change, let kind, let conversationName, let userName, let fromSelf, let fromCli,
                     let mentionsSelf, let backfill):
            try fields.encode(change.kind.rawValue, forKey: .type)
            try fields.encode(change.conversation, forKey: .conversation)
            try fields.encode(kind, forKey: .conversationKind)
            try fields.encode(conversationName, forKey: .conversationName)
            switch change.detail {
            case .reaction(let action, let name, _):
                try fields.encode(action.rawValue, forKey: .action)
                try fields.encode(name, forKey: .reaction)
                try fields.encode(change.ts, forKey: .itemTs)
            case .message, .edit, .delete:
                try fields.encode(change.ts, forKey: .ts)
                try fields.encode(change.threadTs, forKey: .threadTs)
            }
            if change.kind != .delete {
                try fields.encode(change.user, forKey: .user)
                try fields.encode(userName, forKey: .userName)
                try fields.encode(fromSelf, forKey: .fromSelf)
            }
            switch change.detail {
            case .message(let message):
                try fields.encode(message.botId, forKey: .botId)
                try fields.encode(message.subtype, forKey: .subtype)
                try fields.encode((message.files ?? []).map(FileRef.init), forKey: .files)
                try fields.encode(backfill, forKey: .backfill)
            case .edit(_, let previousText):
                try fields.encode(previousText, forKey: .previousText)
            case .delete, .reaction: break
            }
            if change.kind == .message || change.kind == .edit {
                try fields.encode(change.text, forKey: .text)
                try fields.encode(fromCli, forKey: .fromCli)
                try fields.encode(mentionsSelf, forKey: .mentionsSelf)
            } else if change.kind == .delete, fromCli {
                try fields.encode(fromCli, forKey: .fromCli)
            }
        }
    }

    func line() throws -> Data {
        // JSONEncoder does not preserve the order of a keyed container.
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        guard let values = object as? [String: Any] else { throw RemoteError.internalError(operation: "encode_watch") }
        var line = Data("{".utf8)
        for key in Keys.allCases {
            guard let value = values[key.rawValue] else { continue }
            if line.count > 1 { line.append(0x2c) }
            line.append(contentsOf: "\"\(key.rawValue)\":".utf8)
            line.append(try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
        }
        line.append(contentsOf: "}\n".utf8)
        return line
    }
}
