extension Guide {
    static let findSection = GuideSection(id: "find", title: "Finding conversations and people", body: #"""
    ```sh
    slack-remote channels [--team T] [--source member|all] [--include-archived] [--limit N] [--allow-partial] [--timeout S]
    slack-remote members (--dest NAME | --team T --channel C) [--limit N] [--allow-partial] [--timeout S]
    slack-remote people [--team T] [--include-bots] [--include-deleted] [--limit N] [--allow-partial] [--timeout S]
    slack-remote dest add NAME --team T --channel C [--timeout S]
    slack-remote dest list [--timeout S]
    ```

    Use `channels` to find a channel by name. `--source member` is the default and shows memberships, DMs, group DMs, and the self-DM. Use `--source all` for public channels the human has not joined. Add `--include-archived` to include archived channels.

    ```sh
    slack-remote channels --team T0123ABCD | jq -r '.result.channels[] | select(.name=="ops") | .id'
    ```

    ```json
    {"team":"T0123ABCD","source":"member","complete":true,"stopReason":"end_of_list","pages":1,"channels":[{"id":"C0123ABCD","name":"ops","kind":"channel","archived":false},{"id":"D0123ABCD","name":"Example Person","kind":"dm","archived":false,"user":"U0123ABCD"}]}
    ```

    `kind` is `channel`, `private_channel`, `dm`, `group_dm` or `self_dm`. A `dm` row can include the other person's `user`. `name` can be absent.

    Use `members` to see who belongs to one conversation. A member row has a `user` ID and a resolved `name` when available.

    ```sh
    slack-remote members --team T0123ABCD --channel C0123ABCD | jq -r '.result.members[].user'
    ```

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","complete":true,"stopReason":"end_of_list","pages":1,"members":[{"user":"U0123ABCD","name":"Example Person"}]}
    ```

    Use `people` to find someone by handle or display name. Add `--include-bots` for bots, app users and Slackbot, and `--include-deleted` for deleted users. To include deleted bots, use both. A handle (`name`), `realName` or `displayName` can be absent. Then find the `dm` conversation with the matching `user` ID in `channels`.

    ```sh
    slack-remote people --team T0123ABCD | jq -r '.result.people[] | select(.name=="example-person") | .user'
    slack-remote channels --team T0123ABCD | jq -r '.result.channels[] | select(.kind=="dm" and .user=="U0123ABCD") | .id'
    ```

    ```json
    {"team":"T0123ABCD","complete":true,"stopReason":"end_of_list","pages":1,"people":[{"user":"U0123ABCD","name":"example-person","realName":"Example Person","displayName":"Example Person","isBot":false,"deleted":false}]}
    ```

    `channels`, `members` and `people` accept `--limit` from 1 to 5,000, default 500. `people` counts users who pass the filters. For `complete`, `stopReason`, `pages` and `--allow-partial`, see `read`.

    Save a local alias with `dest add`. It creates or replaces that name without opening Slack. `dest list` returns the same map, empty if no config exists. Use either command without a running app.

    ```sh
    slack-remote dest add ops --team T0123ABCD --channel C0123ABCD
    slack-remote dest list | jq '.result.destinations.ops'
    ```

    ```json
    {"destinations":{"ops":{"team":"T0123ABCD","conversation":"C0123ABCD"}}}
    ```
    """#)
}
