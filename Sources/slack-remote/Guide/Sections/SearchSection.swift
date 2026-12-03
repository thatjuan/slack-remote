extension Guide {
    static let searchSection = GuideSection(id: "search", title: "Searching", body: #"""
    ```sh
    slack-remote search --query TEXT [--type messages|files] [--team T] [--in NAME | --in-channel C] [--from-me] [--has-link] [--threads-only] [--sort score|timestamp] [--limit N] [--allow-partial] [--timeout S]
    ```

    Use `search` to find older messages or files across a workspace. Use `read` to get history from one conversation. Pass a nonblank Slack query. The defaults are `--type messages` and `--sort score`. Use `--sort timestamp` for newest first. Set `--limit` from 1 to 1,000, default 50.

    Use `--in NAME` to search a saved destination. If you also give `--team`, it must match the destination's workspace. Use `--in-channel C` to search a conversation ID in the selected workspace. Without a destination supplying the workspace, select `--team` when multiple workspaces are active.

    The CLI appends modifiers in this order.

    | Flag | Slack modifier |
    | --- | --- |
    | `--in`, `--in-channel` | `in:#channel-name` for a channel or `in:@username` for a DM. Group DMs return `unsupported_destination`. |
    | `--from-me` | `from:<@U0123ABCD>` with the signed-in user ID. |
    | `--has-link` | `has:link` |
    | `--threads-only` | `is:thread` |

    ```sh
    slack-remote search --team T0123ABCD --query 'deploy' --from-me | jq -r '.result.results[].permalink'
    ```

    ```json
    {"team":"T0123ABCD","type":"messages","query":"deploy from:<@U0123ABCD>","total":1,"complete":true,"stopReason":"end_of_list","pages":1,"results":[{"ts":"1700000000.000100","conversation":"C0123ABCD","conversationName":"ops","user":"U0123ABCD","userName":"Example Person","text":"Deploy complete","permalink":"https://example.slack.com/archives/C0123ABCD/p1700000000000100"}]}
    ```

    With `--type files`, each row has a file `id` and may include its `name`, `title`, MIME type, byte size, owner ID and display name, Unix creation time, and permalink. Use `jq -r '.result.results[].id'` for file IDs.

    ```json
    {"team":"T0123ABCD","type":"files","query":"report","total":1,"complete":true,"stopReason":"end_of_list","pages":1,"results":[{"id":"F0123ABCD","name":"report.pdf","title":"Report","mimetype":"application/pdf","size":24576,"user":"U0123ABCD","userName":"Example Person","created":1700000000,"permalink":"https://example.slack.com/files/U0123ABCD/F0123ABCD/report.pdf"}]}
    ```

    `query` includes the modifiers sent to Slack. `total` is Slack's count before local filtering. The CLI checks the requested conversation and author for each match, using Slack's share metadata for files. A `filtered_<n>` warning records the number of matches dropped. Results follow Slack's order. Search uses numbered pages with a fixed page size. For `complete`, `stopReason`, `pages` and `--allow-partial`, see `read`.
    """#)
}
