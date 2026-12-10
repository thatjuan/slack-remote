import Foundation

/// The CLI's destination selection, resolved against the helper's config.
public enum WriteTarget: Codable, Equatable, Sendable {
    case named(String)
    case explicit(Destination)

    func resolve(using config: Config?) throws -> Destination {
        switch self {
        case .named(let name):
            guard let destination = config?.destinations[name] else { throw RemoteError.unsupportedDestination }
            return destination
        case .explicit(let destination):
            return destination
        }
    }
}

/// A write either returns a plan or the receipt from Slack.
public enum WriteResult<Receipt: Encodable & Sendable>: Encodable, Sendable {
    case dryRun(WritePreview)
    case completed(Receipt)

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .dryRun(let preview): try preview.encode(to: encoder)
        case .completed(let receipt): try receipt.encode(to: encoder)
        }
    }
}

/// A plan for a workspace and account verified by preflight, with a destination when applicable.
public struct WritePreview: Encodable, Sendable {
    public struct Account: Encodable, Sendable {
        public let user: UserID
        public let userName: String
    }

    public let dryRun = true
    public let team: TeamID
    public let conversation: ConversationID?
    public let conversationName: String?
    public let account: Account
    public let plan: [String]

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(dryRun, forKey: .dryRun)
        try fields.encode(team, forKey: .team)
        try fields.encode(conversation, forKey: .conversation)
        try fields.encode(conversationName, forKey: .conversationName)
        try fields.encode(account, forKey: .account)
        try fields.encode(plan, forKey: .plan)
    }

    private enum CodingKeys: String, CodingKey {
        case dryRun, team, conversation, conversationName, account, plan
    }
}

/// Resolves the recorded team after checking the client uses the same Slack identity.
func verifiedTeam(for api: SlackAPI, in context: OperationContext) async throws -> AccountRecord.Team {
    let records = await context.accounts()
    let selection = try AccountSelection.resolve(api.team, in: records)
    guard api.user == selection.team.user else { throw RemoteError.accountMismatch }
    return selection.team
}

/// Checks the account and write allowlist before input validation or Slack requests.
struct WritePreflight {
    let destination: Destination
    let api: SlackAPI
    let conversations: ConversationDirectory

    private struct ConversationInfo: Decodable {
        struct Channel: Decodable {
            let name: String?
            let isChannel: Bool?
            let isGroup: Bool?
            let isIm: Bool?
            let isMpim: Bool?
            let isMember: Bool?
            let isArchived: Bool?
        }

        let channel: Channel
    }

    private struct ThreadInfo: Decodable {
        struct Message: Decodable {
            let ts: String
            let threadTs: String?
        }

        let messages: [Message]
    }

    init(_ target: WriteTarget, in context: OperationContext) async throws {
        destination = try target.resolve(using: context.config)
        api = try await context.api(destination.team)
        conversations = context.conversations
        try context.policy().check(.write, team: destination.team, conversation: destination.conversation)
        try context.config?.requireWriteAllowed(to: destination)
    }

    /// Verifies the conversation and, when supplied, that the timestamp is a thread root.
    func verifyConversation(thread: String? = nil) async throws -> String? {
        let params = ["channel": destination.conversation.rawValue]
        let info = try await api.call("conversations.info", params, as: ConversationInfo.self)
        if info.channel.isArchived == true {
            throw RemoteError.destinationUnavailable(reason: .archived)
        }
        let isChannel = info.channel.isChannel == true || info.channel.isGroup == true ||
            destination.conversation.kind == .channel
        if isChannel, info.channel.isIm != true, info.channel.isMpim != true, info.channel.isMember == false {
            throw RemoteError.destinationUnavailable(reason: .notAMember)
        }
        if let thread {
            var params = params
            params["ts"] = thread
            params["limit"] = "1"
            let info = try await api.call("conversations.replies", params, as: ThreadInfo.self)
            guard let root = info.messages.first, root.ts == thread, root.threadTs == nil || root.threadTs == thread else {
                throw RemoteError.messageNotFound
            }
        }
        await conversations.cacheName(info.channel.name, for: destination)
        return info.channel.name
    }

    /// Fetches the message at `ts`, top-level or in a thread, and checks the signed-in user wrote it.
    func verifyOwnMessage(_ ts: String) async throws -> SlackMessage {
        var params = ["channel": destination.conversation.rawValue, "latest": ts, "oldest": ts,
                      "inclusive": "true", "limit": "1"]
        let history = try await api.call("conversations.history", params, as: MessagePage.self)
        var message = history.messages.first { $0.ts == ts }
        if message == nil {
            params["ts"] = ts
            params["limit"] = "2"
            let replies = try await api.call("conversations.replies", params, as: MessagePage.self)
            message = replies.messages.first { $0.ts == ts }
        }
        guard let message else { throw RemoteError.messageNotFound }
        guard message.user == api.user else { throw RemoteError.notMessageAuthor }
        return message
    }

    /// Uses the same identity as the team-bound client for the dry-run plan.
    func preview(_ plan: String, conversationName: String?, in context: OperationContext) async throws -> WritePreview {
        let team = try await verifiedTeam(for: api, in: context)
        return WritePreview(team: api.team, conversation: destination.conversation, conversationName: conversationName,
                            account: .init(user: api.user, userName: team.userName), plan: [plan])
    }

    /// Builds the safe-mode approval prompt using the same verified identity and summary as dry-run.
    func approvalRequest(command: String, summary: String, conversationName: String?, thread: String? = nil,
                         text: String? = nil, previousText: String? = nil, attachment: String? = nil,
                         in context: OperationContext) async throws -> ApprovalRequest {
        let team = try await verifiedTeam(for: api, in: context)
        return ApprovalRequest(command: command, team: api.team, teamName: team.name, userName: team.userName,
                               conversation: destination.conversation, conversationName: conversationName,
                               thread: thread, summary: summary, text: text, previousText: previousText,
                               attachment: attachment)
    }
}

/// Posts to the conversation's main timeline.
public struct SendRequest: RemoteOperation, Equatable {
    public let target: WriteTarget
    public let text: String
    public let allowBroadcast: Bool
    public let dryRun: Bool

    public init(target: WriteTarget, text: String, allowBroadcast: Bool = false, dryRun: Bool = false) {
        self.target = target
        self.text = text
        self.allowBroadcast = allowBroadcast
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<MessageReceipt> {
        try await postMessage(target: target, text: text, allowBroadcast: allowBroadcast, dryRun: dryRun, in: context)
    }
}

/// Posts to a verified thread and optionally broadcasts the reply to its conversation.
public struct ReplyRequest: RemoteOperation, Equatable {
    public let target: WriteTarget
    public let thread: String
    public let text: String
    public let alsoSendToChannel: Bool
    public let allowBroadcast: Bool
    public let dryRun: Bool

    public init(target: WriteTarget, thread: String, text: String, alsoSendToChannel: Bool = false,
                allowBroadcast: Bool = false, dryRun: Bool = false) {
        self.target = target
        self.thread = thread
        self.text = text
        self.alsoSendToChannel = alsoSendToChannel
        self.allowBroadcast = allowBroadcast
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<MessageReceipt> {
        try await postMessage(target: target, text: text, allowBroadcast: allowBroadcast, dryRun: dryRun,
                              thread: (thread, alsoSendToChannel), in: context)
    }
}

/// The timestamp Slack returned for a posted message.
public struct MessageReceipt: Encodable, Sendable {
    public let team: TeamID
    public let conversation: ConversationID
    public let thread: String?
    public let sent = true
    public let ts: String
}

private struct PostedMessage: Decodable {
    let ts: String
}

/// Shares the text rules and posting behavior for messages and replies.
private func postMessage(target: WriteTarget, text: String, allowBroadcast: Bool, dryRun: Bool,
                         thread: (ts: String, broadcast: Bool)? = nil, in context: OperationContext)
    async throws -> WriteResult<MessageReceipt> {
    let preflight = try await WritePreflight(target, in: context)
    try MessageText.validate(text, allowBroadcast: allowBroadcast)
    if let thread, !SlackTimestamp.isValid(thread.ts) { throw RemoteError.messageNotFound }
    let name = try await preflight.verifyConversation(thread: thread?.ts)
    let summary = thread.map {
        "post reply in thread \($0.ts) (\(text.count) characters)" + ($0.broadcast ? ", also to channel" : "")
    } ?? "post message (\(text.count) characters)"
    if dryRun {
        return .dryRun(try await preflight.preview(summary, conversationName: name, in: context))
    }
    let approval = try await preflight.approvalRequest(command: thread == nil ? "send" : "reply", summary: summary,
                                                       conversationName: name, thread: thread?.ts, text: text,
                                                       in: context)
    let deadline = try await context.approve(approval)
    let destination = preflight.destination
    let api = try await context.apiUntil(destination.team, deadline)
    var params = ["channel": destination.conversation.rawValue, "text": text]
    if let thread {
        params["thread_ts"] = thread.ts
        params["reply_broadcast"] = String(thread.broadcast)
    }
    return try await context.recordSent(destination) { [params] in
        let response: PostedMessage
        do { response = try await api.call("chat.postMessage", params) }
        catch RemoteError.networkUnavailable { throw RemoteError.sendUnconfirmed }
        let receipt = MessageReceipt(team: destination.team, conversation: destination.conversation,
                                     thread: thread?.ts, ts: response.ts)
        return (.completed(receipt), receipt.ts)
    }
}

/// Adds an emoji by message timestamp, including messages within threads.
public struct ReactRequest: RemoteOperation, Equatable {
    public struct Receipt: Encodable, Sendable {
        public let team: TeamID
        public let conversation: ConversationID
        public let ts: String
        public let emoji: String
        public let reacted = true
        public let alreadyReacted: Bool
    }

    public let target: WriteTarget
    public let ts: String
    public let emoji: String
    public let dryRun: Bool

    public init(target: WriteTarget, ts: String, emoji: String, dryRun: Bool = false) {
        self.target = target
        self.ts = ts
        self.emoji = emoji
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<Receipt> {
        let preflight = try await WritePreflight(target, in: context)
        guard MessageText.isEmojiName(emoji) else { throw RemoteError.unsafeText(reason: "invalid_emoji_name") }
        guard SlackTimestamp.isValid(ts) else { throw RemoteError.messageNotFound }
        let name = try await preflight.verifyConversation()
        let summary = "add reaction :\(emoji): to \(ts)"
        if dryRun {
            return .dryRun(try await preflight.preview(summary, conversationName: name, in: context))
        }
        let approval = try await preflight.approvalRequest(command: "react", summary: summary,
                                                           conversationName: name, in: context)
        let deadline = try await context.approve(approval)
        let destination = preflight.destination
        let api = try await context.apiUntil(destination.team, deadline)
        let params = ["channel": destination.conversation.rawValue, "timestamp": ts, "name": emoji]
        let alreadyReacted: Bool
        do {
            _ = try await api.call("reactions.add", params, as: SlackAcknowledgement.self)
            alreadyReacted = false
        } catch RemoteError.slackAPI(_, "already_reacted") {
            alreadyReacted = true
        } catch RemoteError.slackAPI(_, "invalid_name") {
            throw RemoteError.unsafeText(reason: "invalid_emoji_name")
        } catch RemoteError.networkUnavailable {
            throw RemoteError.reactionUnconfirmed
        }
        return .completed(.init(team: destination.team, conversation: destination.conversation, ts: ts, emoji: emoji,
                                alreadyReacted: alreadyReacted))
    }
}

/// Replaces the text of a message the signed-in user posted.
public struct EditRequest: RemoteOperation, Equatable {
    public struct Receipt: Encodable, Sendable {
        public let team: TeamID
        public let conversation: ConversationID
        public let ts: String
        public let edited = true
    }

    public let target: WriteTarget
    public let ts: String
    public let text: String
    public let allowBroadcast: Bool
    public let dryRun: Bool

    public init(target: WriteTarget, ts: String, text: String, allowBroadcast: Bool = false, dryRun: Bool = false) {
        self.target = target
        self.ts = ts
        self.text = text
        self.allowBroadcast = allowBroadcast
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<Receipt> {
        let preflight = try await WritePreflight(target, in: context)
        guard SlackTimestamp.isValid(ts) else { throw RemoteError.messageNotFound }
        try MessageText.validate(text, allowBroadcast: allowBroadcast)
        let name = try await preflight.verifyConversation()
        let message = try await preflight.verifyOwnMessage(ts)
        let summary = "edit message \(ts) (\(text.count) characters)"
        if dryRun {
            return .dryRun(try await preflight.preview(summary, conversationName: name, in: context))
        }
        let approval = try await preflight.approvalRequest(command: "edit", summary: summary, conversationName: name,
                                                           text: text, previousText: message.text, in: context)
        let deadline = try await context.approve(approval)
        let destination = preflight.destination
        let api = try await context.apiUntil(destination.team, deadline)
        guard api.user == preflight.api.user else { throw RemoteError.accountMismatch }
        let params = ["channel": destination.conversation.rawValue, "ts": ts, "text": text]
        return try await context.recordSent(destination) {
            do {
                _ = try await api.call("chat.update", params, as: SlackAcknowledgement.self)
            } catch RemoteError.networkUnavailable {
                throw RemoteError.editUnconfirmed
            } catch RemoteError.slackAPI(_, "cant_update_message") {
                throw RemoteError.notMessageAuthor
            }
            let receipt = Receipt(team: destination.team, conversation: destination.conversation, ts: ts)
            return (.completed(receipt), ts)
        }
    }
}

/// Deletes a message the signed-in user posted.
public struct DeleteRequest: RemoteOperation, Equatable {
    public struct Receipt: Encodable, Sendable {
        public let team: TeamID
        public let conversation: ConversationID
        public let ts: String
        public let deleted = true
    }

    public let target: WriteTarget
    public let ts: String
    public let dryRun: Bool

    public init(target: WriteTarget, ts: String, dryRun: Bool = false) {
        self.target = target
        self.ts = ts
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<Receipt> {
        let preflight = try await WritePreflight(target, in: context)
        guard SlackTimestamp.isValid(ts) else { throw RemoteError.messageNotFound }
        let name = try await preflight.verifyConversation()
        let message = try await preflight.verifyOwnMessage(ts)
        let summary = "delete message \(ts)"
        if dryRun {
            return .dryRun(try await preflight.preview(summary, conversationName: name, in: context))
        }
        let approval = try await preflight.approvalRequest(command: "delete", summary: summary,
                                                           conversationName: name, text: message.text, in: context)
        let deadline = try await context.approve(approval)
        let destination = preflight.destination
        let api = try await context.apiUntil(destination.team, deadline)
        guard api.user == preflight.api.user else { throw RemoteError.accountMismatch }
        let params = ["channel": destination.conversation.rawValue, "ts": ts]
        return try await context.recordSent(destination) {
            do {
                _ = try await api.call("chat.delete", params, as: SlackAcknowledgement.self)
            } catch RemoteError.networkUnavailable {
                throw RemoteError.deleteUnconfirmed
            } catch RemoteError.slackAPI(_, "cant_delete_message") {
                throw RemoteError.notMessageAuthor
            }
            let receipt = Receipt(team: destination.team, conversation: destination.conversation, ts: ts)
            return (.completed(receipt), ts)
        }
    }
}

/// A successful Slack response whose body carries no data used by the command.
struct SlackAcknowledgement: Decodable {}
