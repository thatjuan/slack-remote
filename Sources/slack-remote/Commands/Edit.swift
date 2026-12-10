import ArgumentParser
import SlackRemoteCore

/// Parses replacement text for a message addressed by its own timestamp.
struct Edit: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Replace the text of your own Slack message.")

    @OptionGroup var options: WriteOptions
    @Option(help: "The Slack message timestamp.", transform: writeTimestamp) var ts: String
    @Option(help: "Replacement message text.") var text: String
    @Flag(help: "Allow here, channel and everyone mentions.") var allowBroadcast = false

    func run() throws {
        let request = EditRequest(target: try options.destination(), ts: ts, text: text,
                                  allowBroadcast: allowBroadcast, dryRun: options.dryRun)
        throw ExitCode(HelperClient.call(command: "edit", operation: .edit(request), timeout: options.command.timeout))
    }
}
