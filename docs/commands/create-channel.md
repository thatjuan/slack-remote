# create-channel

Create a public or private Slack channel. The signed-in user is its only initial member.

```sh
slack-remote create-channel --team T0123ABCD --name incident-42 --private
```

`--team` is required. Use 1–80 lowercase letters, digits, hyphens or underscores for `--name`. A leading `#` or any other invalid name gives `unsafe_text` with reason `invalid_channel_name`. Channels are public by default.

Read-Only and Locked workspaces return `policy_denied`. If the config restricts writes to saved destinations, creation returns `write_not_allowed`. Both rules also apply to `--dry-run`. Safe mode requires approval. A dry run shows the plan and skips approval. Use `--timeout S` to change the 15-second default.

A successful result contains `team`, `conversation`, `name`, `private` and `created: true`. If the name is already in use, the command returns `slack_api_error` with `error.details.error` set to `name_taken`. If Slack does not respond, the command returns `create_unconfirmed`. Run `channels --team T0123ABCD` before retrying.

Save the new channel as a destination using the returned `conversation` ID.

```sh
slack-remote dest add incident-42 --team T0123ABCD --channel C0123ABCD
```
