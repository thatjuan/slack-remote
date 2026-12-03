import Foundation

struct WatchHistory {
    static let limit = 1_000
    let messages: [SlackEvent.Change]
    let truncated: Bool

    static func load(_ conversation: ConversationID, since: String, thread: String?, using api: SlackAPI) async throws -> Self {
        var params = ["channel": conversation.rawValue, "oldest": since, "inclusive": "false"]
        params["ts"] = thread
        // Slack returns history newest first and thread replies oldest first. Keep one extra to detect truncation.
        let page = try await api.paginate(thread == nil ? "conversations.history" : "conversations.replies",
                                          params, limit: limit + 1, keepLast: thread != nil, as: MessagePage.self) {
            messages, _ in messages.filter { $0.ts > since && $0.ts != thread }
        }
        guard page.stopReason != .deadline else { throw RemoteError.timeout }
        let newest = thread == nil ? page.items.prefix(limit) : page.items.suffix(limit)
        return Self(messages: newest.map { .history($0, in: conversation) }, truncated: page.items.count > limit)
    }
}
