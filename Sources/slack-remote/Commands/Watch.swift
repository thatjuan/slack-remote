import ArgumentParser
import Foundation
import SlackRemoteCore

struct Watch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Stream matching Slack events as JSON Lines.",
        discussion: "--timeout limits setup and the first connection. Use --for to limit the watch itself."
    )

    @OptionGroup var options: CommandOptions
    @OptionGroup var workspace: WorkspaceOptions
    @Option(help: "Slack conversation ID. Repeat to watch more conversations.", transform: { raw in
        guard let conversation = ConversationID(raw) else { throw ValidationError("Expected a Slack conversation ID.") }
        return conversation
    }) var channel: [ConversationID] = []
    @Option(help: "Configured destination name. Repeat to watch more destinations.") var dest: [String] = []
    @Flag(help: "Watch direct, group and self messages.") var dm = false
    @Flag(help: "Watch messages that mention the signed-in user.") var mentions = false
    @Flag(help: "Watch every conversation the signed-in user belongs to.") var all = false
    @Option(help: "Watch replies and reactions in this thread.", transform: writeTimestamp) var thread: String?
    @Option(help: "Replay messages after this Slack timestamp in named conversations.", transform: writeTimestamp) var since: String?
    @Option(help: "Keep events from this user ID, bot ID or me. Repeat to allow more authors.") var from: [String] = []
    @Flag(help: "Drop events authored by the signed-in user.") var ignoreSelf = false
    @Flag(help: "Keep messages posted by slack-remote.") var includeCliPosts = false
    @Option(help: "Match message or edit text against a regular expression.") var match: String?
    @Option(help: "Comma-separated event types: message,edit,delete,reaction.") var events = "message"
    @Option(help: "Run this shell command for each event line on stdin.") var exec: String?
    @Option(help: "Stop after writing this many matching events.") var count: Int?
    @Option(name: .customLong("for"), help: "Stop watching after this many seconds.") var duration: Double?

    func validate() throws {
        let namedCount = channel.count + dest.count
        guard namedCount > 0 || dm || mentions || all else {
            throw ValidationError("Supply at least one of --channel, --dest, --dm, --mentions or --all.")
        }
        guard !all || (namedCount == 0 && !dm && !mentions) else {
            throw ValidationError("--all cannot be combined with other scope flags.")
        }
        guard channel.isEmpty || workspace.team != nil else { throw ValidationError("--channel requires --team.") }
        guard dest.allSatisfy(Config.isValidName) else { throw ValidationError("Invalid destination name.") }
        if thread != nil, namedCount != 1 || dm || mentions || all {
            throw ValidationError("--thread requires exactly one --channel or --dest and no other scope flags.")
        }
        if since != nil, dm || mentions || all {
            throw ValidationError("--since requires --channel or --dest without --dm, --mentions or --all.")
        }
        if let count, count < 1 { throw ValidationError("--count must be greater than zero.") }
        if let duration, !duration.isFinite || duration <= 0 {
            throw ValidationError("--for must be a finite number greater than zero.")
        }
        if let match, (try? NSRegularExpression(pattern: match)) == nil {
            throw ValidationError("--match must be a valid regular expression.")
        }
        _ = try eventKinds()
    }

    func run() throws {
        var targets = dest.map(WriteTarget.named)
        if let team = workspace.team {
            targets += channel.map { .explicit(Destination(team: team, conversation: $0)) }
        }
        let filter = WatchFilter(team: workspace.team, targets: targets, dm: dm, mentions: mentions, all: all,
                                 thread: thread, from: from, ignoreSelf: ignoreSelf, includeCliPosts: includeCliPosts,
                                 pattern: match, events: try eventKinds())
        let handler = exec.map(WatchCommandHandler.init)
        try CommandSupport.call("watch", timeout: options.timeout, onStdout: handler.map { handler in
            { try handler.run($0) }
        }, onSignal: handler.map { handler in
            { @Sendable in handler.interrupt($0) }
        }) {
            .watch(.init(filter: filter, since: since, count: count, duration: duration))
        }
    }

    private func eventKinds() throws -> Set<SlackEvent.Kind> {
        try Set(events.split(separator: ",", omittingEmptySubsequences: false).map { name in
            guard let kind = SlackEvent.Kind(rawValue: String(name)) else {
                throw ValidationError("--events must be a comma-separated subset of message,edit,delete,reaction.")
            }
            return kind
        })
    }
}
