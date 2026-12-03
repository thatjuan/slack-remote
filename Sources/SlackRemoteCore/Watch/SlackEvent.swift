import Foundation
import os

/// The RTM frames used by watch. Workspace identity comes from the receiving socket.
public enum SlackEvent: Decodable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case message, edit, delete, reaction
    }

    public enum ReactionAction: String, Sendable {
        case added, removed
    }

    struct MessageBody: Decodable, Sendable {
        let ts: String?
        let threadTs: String?
        let user: String?
        let botId: String?
        let botProfile: SlackMessage.BotProfile?
        let username: String?
        let subtype: String?
        let text: String?
        let files: [SlackFile]?
    }

    public struct Change: Sendable {
        enum Detail: Sendable {
            case message(MessageBody)
            case edit(MessageBody, previousText: String?)
            case delete(MessageBody?, threadTs: String?)
            case reaction(ReactionAction, name: String, user: String?)
        }

        public let ts: String
        let conversation: ConversationID
        let detail: Detail

        var kind: Kind {
            switch detail {
            case .message: return .message
            case .edit: return .edit
            case .delete: return .delete
            case .reaction: return .reaction
            }
        }

        private var message: MessageBody? {
            switch detail {
            case .message(let message), .edit(let message, _): return message
            case .delete(let previous, _): return previous
            case .reaction: return nil
            }
        }

        var threadTs: String? {
            if case .delete(let previous, let threadTs) = detail { return previous?.threadTs ?? threadTs }
            return message?.threadTs
        }
        var botId: String? { message?.botId }
        var botName: String? { message?.botProfile?.name ?? message?.username }
        var isBot: Bool { botId != nil || message?.subtype == "bot_message" }
        var text: String? { kind == .delete ? nil : message?.text }
        var user: String? {
            if case .reaction(_, _, let user) = detail { return user }
            return message?.user
        }

        static func history(_ message: SlackMessage, in conversation: ConversationID) -> Self {
            let body = MessageBody(ts: message.ts, threadTs: message.threadTs, user: message.user?.rawValue,
                                   botId: message.botId, botProfile: message.botProfile, username: message.username,
                                   subtype: message.subtype, text: message.text, files: message.files)
            return Change(ts: message.ts, conversation: conversation, detail: .message(body))
        }

        func mentions(_ user: UserID) -> Bool {
            // Slack writes mentions with an optional label after the user ID.
            let pattern = "<@\(user.rawValue)(>|\\|[^>]*>)"
            return text?.range(of: pattern, options: .regularExpression) != nil
        }
    }

    case hello
    case goodbye
    case pong
    case change(Change)

    private static let log = Logger(subsystem: "com.thatjuan.slack-remote.helper", category: "watch")

    private enum Keys: String, CodingKey {
        case type, subtype, channel, message, previousMessage, deletedTs, threadTs, item, reaction, user
    }

    private struct Item: Decodable {
        let type: String
        let channel: ConversationID?
        let ts: String?
    }

    private enum Dropped: Error { case frame }

    public static func decode(_ data: Data) -> SlackEvent? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Self.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        let type = try fields.decode(String.self, forKey: .type)
        switch type {
        case "hello": self = .hello
        case "goodbye": self = .goodbye
        case "pong": self = .pong
        case "message":
            switch try fields.decodeIfPresent(String.self, forKey: .subtype) {
            case nil, "thread_broadcast", "bot_message", "file_share", "me_message":
                let message = try MessageBody(from: decoder)
                guard let ts = message.ts else { throw Dropped.frame }
                self = .change(.init(ts: ts, conversation: try fields.decode(ConversationID.self, forKey: .channel),
                                     detail: .message(message)))
            case "message_changed":
                let message = try fields.decode(MessageBody.self, forKey: .message)
                let previous = try fields.decodeIfPresent(MessageBody.self, forKey: .previousMessage)
                guard let ts = message.ts, previous?.text != message.text else { throw Dropped.frame }
                self = .change(.init(ts: ts, conversation: try fields.decode(ConversationID.self, forKey: .channel),
                                     detail: .edit(message, previousText: previous?.text)))
            case "message_deleted":
                self = .change(.init(ts: try fields.decode(String.self, forKey: .deletedTs),
                                     conversation: try fields.decode(ConversationID.self, forKey: .channel),
                                     detail: .delete(try fields.decodeIfPresent(MessageBody.self, forKey: .previousMessage),
                                                     threadTs: try fields.decodeIfPresent(String.self, forKey: .threadTs))))
            default: throw Dropped.frame
            }
        case "reaction_added", "reaction_removed":
            let item = try fields.decode(Item.self, forKey: .item)
            guard item.type == "message", let channel = item.channel, let ts = item.ts else { throw Dropped.frame }
            let action: ReactionAction = type == "reaction_added" ? .added : .removed
            self = .change(.init(ts: ts, conversation: channel,
                                 detail: .reaction(action, name: try fields.decode(String.self, forKey: .reaction),
                                                   user: try fields.decodeIfPresent(String.self, forKey: .user))))
        default:
            Self.log.debug("Ignored RTM type \(type, privacy: .public)")
            throw Dropped.frame
        }
    }
}
