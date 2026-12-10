/// Creates a public or private channel in one workspace as the signed-in user.
public struct CreateChannelRequest: RemoteOperation, Equatable {
    public struct Receipt: Encodable, Sendable {
        public let team: TeamID
        public let conversation: ConversationID
        public let name: String
        public let `private`: Bool
        public let created = true
    }

    private struct CreatedChannel: Decodable {
        struct Channel: Decodable {
            let id: ConversationID
            let name: String
            let isPrivate: Bool?
        }

        let channel: Channel
    }

    public let team: TeamID
    public let name: String
    public let isPrivate: Bool
    public let dryRun: Bool

    public init(team: TeamID, name: String, isPrivate: Bool = false, dryRun: Bool = false) {
        self.team = team
        self.name = name
        self.isPrivate = isPrivate
        self.dryRun = dryRun
    }

    public func run(in context: OperationContext) async throws -> WriteResult<Receipt> {
        let api = try await context.api(team)
        try context.policy().check(.write, team: team)
        if context.config?.restrictWritesToDestinations == true {
            throw RemoteError.writeNotAllowed
        }
        guard MessageText.isChannelName(name) else {
            throw RemoteError.unsafeText(reason: "invalid_channel_name")
        }

        let summary = "create \(isPrivate ? "private" : "public") channel #\(name)"
        let account = try await verifiedTeam(for: api, in: context)
        if dryRun {
            return .dryRun(WritePreview(team: team, conversation: nil, conversationName: nil,
                                        account: .init(user: api.user, userName: account.userName), plan: [summary]))
        }

        let approval = ApprovalRequest(command: "create-channel", team: team, teamName: account.name,
                                       userName: account.userName, summary: summary)
        let deadline = try await context.approve(approval)
        let writeAPI = try await context.apiUntil(team, deadline)
        let channel: CreatedChannel.Channel
        do {
            channel = try await writeAPI.call("conversations.create", ["name": name, "is_private": String(isPrivate)],
                                              as: CreatedChannel.self).channel
        } catch RemoteError.networkUnavailable {
            throw RemoteError.createUnconfirmed
        }
        await context.conversations.cacheName(channel.name, for: Destination(team: team, conversation: channel.id))
        return .completed(Receipt(team: team, conversation: channel.id, name: channel.name,
                                  private: channel.isPrivate ?? isPrivate))
    }
}
