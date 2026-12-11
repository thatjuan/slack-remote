extension Guide {
    static let accountsSection = GuideSection(id: "accounts", title: "Accounts and setup", body: #"""
    ```sh
    slack-remote accounts list [--timeout S]
    slack-remote accounts add [--wait] [--timeout S]
    slack-remote accounts remove ACCOUNT_ID [--timeout S]
    slack-remote accounts sync [--timeout S]
    slack-remote whoami [--team T] [--timeout S]
    ```

    Use `accounts list` to inspect stored accounts. An account's state is `active` or `signedOut`. Use `jq -r '.result.accounts[] | select(.state=="active") | .teams[].id'` to list active team IDs.

    ```json
    {"accounts":[{"id":"00000000-0000-4000-8000-000000000001","state":"active","teams":[{"id":"T0123ABCD","name":"Example Workspace","url":"https://example.slack.com","user":"U0123ABCD","userName":"example-person"}]}]}
    ```

    Run `accounts add --wait` when a human is ready to sign in. It opens a window and waits for the human to complete sign-in. An agent cannot complete this step. The default timeout for `accounts add` is 300 seconds. Without `--wait`, the command returns after opening the window with `{"opened":true}`. With `--wait`, `jq -r '.result.added[]'` returns the recorded workspace IDs. Closing the window before an account is recorded returns exit 20 with `sign_in_cancelled`. To restore a signed-out account, have the human choose **Sign In Again…** in the SlackRemote menu.

    ```json
    {"opened":true,"added":["T0123ABCD"]}
    ```

    Run `accounts remove` only if the human asks. It deletes the local account and its stored browser session without confirmation. Pass the account UUID from `.result.accounts[].id`. An unknown UUID returns `no_account`.

    ```json
    {"removed":true}
    ```

    `accounts sync` copies Slack cookies through iCloud Keychain. It does not ask for safe-mode approval. The default timeout is 60 seconds. `status` is `on`, `off`, or `unavailable`, and the command exits 0 for all three. When `status` is not `on`, read `.result.detail`. `imported`, `updated`, `removed`, and `exported` are account UUIDs. A conflict `reason` is `different_user`, `extra_workspaces`, or `winner_unverified`. Locked workspaces are omitted.

    ```json
    {"status":"on","imported":[],"updated":[],"removed":[],"exported":["00000000-0000-4000-8000-000000000001"],"conflicts":[{"team":"T0123ABCD","reason":"different_user"}]}
    ```

    Run `whoami` to verify the selected Slack identity and look up its self-DM. Omit `--team` when exactly one workspace is active. Read `.result.user` for the signed-in user, `.result.account` for the account UUID, and use `jq -er '.result.selfDM'` to get a self-DM ID or fail when it is `null`. If Slack cannot open the self-DM, `selfDM` is `null` and the envelope has a `self_dm_unavailable` warning.

    ```json
    {"team":"T0123ABCD","teamName":"Example Workspace","url":"https://example.slack.com","user":"U0123ABCD","userName":"example-person","selfDM":"D0123ABCD","account":"00000000-0000-4000-8000-000000000001"}
    ```

    Keep `~/.config/slack-remote/config.json` private with mode `0600`. Use `dest add` to save destinations. Set `restrictWritesToDestinations` to `true` to allow writes only to conversations in `destinations`, including when you address one by raw IDs. Set `SLACK_REMOTE_CONFIG` to use a different file. Relative paths resolve from the CLI's working directory. The CLI passes the selected config path to the helper.

    ```json
    {"destinations":{"ops":{"team":"T0123ABCD","conversation":"C0123ABCD"}},"restrictWritesToDestinations":true}
    ```
    """#)
}
