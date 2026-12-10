import ArgumentParser
import SlackRemoteCore

/// Parses a deletion addressed by the message's own timestamp.
struct Delete: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Delete your own Slack message.")

    @OptionGroup var options: WriteOptions
    @Option(help: "The Slack message timestamp.", transform: writeTimestamp) var ts: String

    func run() throws {
        let request = DeleteRequest(target: try options.destination(), ts: ts, dryRun: options.dryRun)
        throw ExitCode(HelperClient.call(command: "delete", operation: .delete(request), timeout: options.command.timeout))
    }
}
