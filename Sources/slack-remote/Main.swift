import ArgumentParser

@main
struct SlackRemote: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "slack-remote",
        abstract: "Read and write Slack through the signed-in sessions in SlackRemote.app.",
        discussion: "Agents: run 'slack-remote instructions' for the full guide.",
        version: SlackRemoteVersion.current,
        subcommands: [
            Instructions.self, Doctor.self, Whoami.self, Accounts.self, Dest.self,
            Read.self, Search.self, Channels.self, Members.self, People.self, Watch.self,
            Send.self, Reply.self, React.self, Edit.self, Delete.self, Upload.self, CreateChannel.self, Download.self,
        ]
    )
}
