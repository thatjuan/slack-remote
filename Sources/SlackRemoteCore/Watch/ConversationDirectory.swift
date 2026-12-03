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

    private var entries: [Destination: Entry] = [:]

    public init() {}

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
