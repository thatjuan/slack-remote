extension Guide {
    static let modelSection = GuideSection(id: "model", title: "How it works", body: #"""
    ```sh
    slack-remote doctor
    ```

    Slack commands use SlackRemote.app. The CLI talks to it over a local socket and tries to launch an installed app if the socket is unavailable. The app holds the human's signed-in Slack web session and uses it to call Slack's Web API. Reads see what the human can see, and writes appear **as that person**. Slack's desktop app is not involved. Reading history, searching and listing preserve unread state.

    Run Slack commands concurrently when needed. Slack's rate limits still apply. The app retries a rate-limited request if the wait fits within the command deadline. `--timeout` defaults to 15 seconds unless a command says otherwise. Pass a finite, positive number of seconds to override it.

    Run `slack-remote instructions` or `slack-remote instructions --list` even before the app is installed. The guide is inside the CLI and needs no app, config or network.
    """#)
}
