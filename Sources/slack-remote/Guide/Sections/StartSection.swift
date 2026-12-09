extension Guide {
    static let startSection = GuideSection(id: "start", title: "Start here", body: #"""
    ```sh
    slack-remote doctor
    slack-remote accounts list
    slack-remote whoami --team T0123ABCD
    slack-remote dest list
    slack-remote read --help
    ```

    1. Run `slack-remote doctor` (optionally `--timeout SECONDS`) to check the app and verify all recorded sessions. If it exits 10 with `helper_unavailable`, run `open ~/Applications/SlackRemote.app`, wait 3 seconds, and retry once. If the `accounts` check fails, have a human sign in (see `accounts`). For a version mismatch or another error, see `output`.
    2. Run `slack-remote accounts list` to get your workspace IDs. With multiple active workspaces, select the intended one with `--team` or use a saved `--dest` that supplies it. Broad watches can span workspaces, as described in `watch`.
    3. Run `slack-remote whoami --team T0123ABCD` with the selected team ID to get the signed-in `user` and the `selfDM` conversation ID. Use the self-DM to test writes. See `recipes` for a test that posts and reads back the message.
    4. Run `slack-remote dest list` to see saved destinations. Prefer `--dest NAME` where supported. Use the placeholder IDs in this guide as examples and substitute the actual IDs before running commands.
    5. Run `slack-remote <command> --help` for exact flags. Run `slack-remote --version` for the CLI version.

    SlackRemote records each command, including its text and workspace, in a local activity log for the human to review.

    Doctor returns checks in order, starting with the helper version, then account counts, then one `session:<TEAM>` check per recorded workspace. Inspect `.result.checks[]` with `jq`. On failure, the checks and the first error go to stderr when available. An unreachable helper can fail before producing checks.

    ```json
    {"checks":[{"name":"helper","ok":true,"detail":"SlackRemote.app 2.1.0"},{"name":"accounts","ok":true,"detail":"1 account, 1 workspace"},{"name":"session:T0123ABCD","ok":true,"detail":"Example as example-user, 100 ms"}]}
    ```
    """#)
}
