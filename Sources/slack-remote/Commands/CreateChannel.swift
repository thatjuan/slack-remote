import ArgumentParser
import SlackRemoteCore

/// Parses a request to create a public or private channel in one workspace.
struct CreateChannel: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "create-channel", abstract: "Create a Slack channel.")

    @OptionGroup var options: CommandOptions
    @Option(help: "Slack workspace ID.", transform: { raw in
        guard let team = TeamID(raw) else { throw ValidationError("Expected a Slack team ID.") }
        return team
    }) var team: TeamID
    @Option(help: "Channel name without a leading #.") var name: String
    @Flag(name: .customLong("private"), help: "Create a private channel.") var isPrivate = false
    @Flag(help: "Verify the workspace and show the planned write.") var dryRun = false

    func run() throws {
        let request = CreateChannelRequest(team: team, name: name, isPrivate: isPrivate, dryRun: dryRun)
        throw ExitCode(HelperClient.call(command: "create-channel", operation: .createChannel(request),
                                         timeout: options.timeout))
    }
}
