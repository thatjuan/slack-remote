import Foundation

struct WatchWorkspace: Sendable {
    let team: TeamID
    let user: UserID
    let userName: String
    let namedConversations: Set<ConversationID>
    let conversations: [ConversationID: ConversationDirectory.Info]
}

public struct WatchFilter: Codable, Equatable, Sendable {
    public let team: TeamID?
    public let targets: [WriteTarget]
    public let dm: Bool
    public let mentions: Bool
    public let all: Bool
    public let thread: String?
    public let from: [String]
    public let ignoreSelf: Bool
    public let includeCliPosts: Bool
    public let pattern: String?
    public let events: Set<SlackEvent.Kind>

    public init(team: TeamID? = nil, targets: [WriteTarget] = [], dm: Bool = false, mentions: Bool = false,
                all: Bool = false, thread: String? = nil, from: [String] = [], ignoreSelf: Bool = false,
                includeCliPosts: Bool = false, pattern: String? = nil, events: Set<SlackEvent.Kind> = [.message]) {
        self.team = team
        self.targets = targets
        self.dm = dm
        self.mentions = mentions
        self.all = all
        self.thread = thread
        self.from = from
        self.ignoreSelf = ignoreSelf
        self.includeCliPosts = includeCliPosts
        self.pattern = pattern
        self.events = events
    }

    var hasBroadScope: Bool { dm || mentions || all }

    func matches(_ event: SlackEvent, in workspace: WatchWorkspace, fromCli: Bool = false) -> Bool {
        guard case .change(let change) = event, let matcher = try? Matcher(filter: self) else { return false }
        return matcher.matchesFilters(change, viewer: workspace.user)
            && matcher.matchesScope(change, in: workspace, kind: workspace.conversations[change.conversation]?.kind)
            && matcher.allowsCliPost(fromCli)
    }

    struct Matcher: Sendable {
        let filter: WatchFilter
        let regex: NSRegularExpression?

        init(filter: WatchFilter) throws {
            self.filter = filter
            regex = try filter.pattern.map { try NSRegularExpression(pattern: $0) }
        }

        func matchesFilters(_ event: SlackEvent.Change, viewer: UserID) -> Bool {
            guard filter.events.contains(event.kind) else { return false }
            if let thread = filter.thread {
                if event.kind == .reaction {
                    guard event.ts == thread else { return false }
                } else {
                    guard event.ts != thread, event.threadTs == thread else { return false }
                }
            }
            let fromSelf = event.user == viewer.rawValue
            if filter.ignoreSelf && fromSelf { return false }
            if !filter.from.isEmpty && !filter.from.contains(where: { author in
                author == "me" ? fromSelf : author == event.user || author == event.botId
            }) { return false }
            if let regex {
                guard let text = event.text,
                      regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return false }
            }
            return true
        }

        func watchesDMs(in team: TeamID) -> Bool {
            filter.dm && (filter.team == nil || filter.team == team)
        }

        func matchesScope(_ event: SlackEvent.Change, in workspace: WatchWorkspace,
                          kind: ChannelsResult.Row.Kind?) -> Bool {
            if workspace.namedConversations.contains(event.conversation) { return true }
            guard filter.team == nil || workspace.team == filter.team else { return false }
            if filter.all || (filter.mentions && event.mentions(workspace.user)) { return true }
            return filter.dm && (kind == .dm || kind == .groupDM || kind == .selfDM)
        }

        func allowsCliPost(_ fromCli: Bool) -> Bool {
            filter.includeCliPosts || !fromCli
        }
    }
}
