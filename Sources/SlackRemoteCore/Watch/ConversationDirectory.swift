import Foundation

/// Conversation records shared by all watchers, cached for an hour.
public actor ConversationDirectory {
    struct Info: Sendable {
        let kind: ChannelsResult.Row.Kind
        let name: String?
        let directUser: UserID?
    }

    private struct Response: Decodable { let channel: SlackConversation }
    private struct Entry {
        let info: Info
        let expires: Date
    }

    private struct CachedName {
        let name: String
        let expires: Date
    }

    private var entries: [Destination: Entry] = [:]
    private var names: [Destination: CachedName] = [:]

    public init() {}

    /// Returns a cached conversation name without making any Slack request.
    public func cachedName(for destination: Destination) -> String? {
        let now = Date()
        if let entry = entries[destination], entry.expires > now, let name = entry.info.name, !name.isEmpty {
            return name
        }
        if let cached = names[destination], cached.expires > now {
            return cached.name
        }
        return nil
    }

    /// Records a conversation name already fetched during an operation for activity log display.
    func cacheName(_ name: String?, for destination: Destination) {
        guard let name, !name.isEmpty else { return }
        names[destination] = CachedName(name: name, expires: Date().addingTimeInterval(3600))
    }

    func info(for conversation: ConversationID, using api: SlackAPI, verify: Bool = false) async throws -> Info {
        let destination = Destination(team: api.team, conversation: conversation)
        if !verify, let entry = entries[destination], entry.expires > Date() { return entry.info }
        let response = try await api.call("conversations.info", ["channel": conversation.rawValue], as: Response.self)
        let channel = response.channel
        guard channel.id == conversation else { throw RemoteError.destinationUnreachable }
        let row = ChannelsResult.Row(channel, viewer: api.user, names: [:])
        let info = Info(kind: row.kind, name: row.kind == .groupDM ? nil : row.name,
                        directUser: channel.isIm == true ? channel.user : nil)
        entries[destination] = Entry(info: info, expires: Date().addingTimeInterval(3600))
        return info
    }
}
