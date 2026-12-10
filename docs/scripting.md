# Scripting slack-remote

Check the exit status before parsing stdout for commands that return a single result. On success these commands write one JSON document to stdout. `watch` streams one compact JSON object per line as events arrive. A command failure writes one JSON document to stderr. Keep the streams separate. Help, `instructions`, and argument errors are plain text. `--version` prints a version string.

```json
{
  "ok": true,
  "command": "dest list",
  "warnings": [],
  "result": { "destinations": {} }
}
```

```json
{
  "ok": false,
  "command": "whoami",
  "error": {
    "code": "team_required",
    "message": "Several Slack workspaces are available. Supply --team.",
    "details": { "teams": "T02R8SSJGCU,T04JKELQC" }
  }
}
```

On failure, `warnings`, `result` and `error.details` may be absent. For example, `doctor` can include its checks on failure. Branch on `error.code`. Use `message` and `details` for diagnostics.

## Command effects

Reading history, downloading files, searching and listing conversations or people leaves Slack unchanged, including the unread state of conversations.

`send` and `reply` post messages, `react` adds an emoji reaction, and `upload` shares a local file. `edit` replaces a message's text and `delete` removes a message. These commands check the account, write allowlist and conversation before calling Slack's write API. A reply or threaded upload also checks the parent message. Edits and deletions check that the signed-in user wrote the target message. See [`send`](commands/send.md), [`reply`](commands/reply.md), [`react`](commands/react.md), [`upload`](commands/upload.md), [`edit`](commands/edit.md), and [`delete`](commands/delete.md).

Channel creation checks the account and workspace access. It fails if the config restricts writes to saved destinations. See [`create-channel`](commands/create-channel.md).

Pass `--dry-run` to run those checks and return a plan without changing Slack. The result contains `dryRun: true`, `team`, `conversation`, `conversationName`, `account` with `user` and `userName`, and a `plan` array. `conversationName` can be `null`. For channel creation, both `conversation` and `conversationName` are `null`.

Exit status 17 means Slack may have applied a write. Run `channels --team T` to verify channel creation before retrying. For other writes, check the conversation or thread. A successful upload with `share_pending` means Slack confirmed the file, and its share timestamp is still pending.

`dest add` saves a destination to local configuration. `accounts add` opens sign-in, and `accounts remove` removes the local account and its stored session. `whoami` looks up the self-DM with Slack's `conversations.open`.

## Exit statuses

| Status | Error codes and conditions |
| --- | --- |
| 0 | Success, help or version |
| 1 | `internal`, `not_implemented` |
| 10 | `helper_unavailable`, `helper_version_mismatch` |
| 11 | `session_unavailable`, `network_unavailable` |
| 13 | `destination_unreachable`, `unsupported_destination`, `message_not_found`, `file_not_found` |
| 14 | `rate_limited` |
| 15 | `unsafe_text`, `write_not_allowed`, `file_rejected`, `not_message_author` |
| 16 | `policy_denied`, `approval_denied` |
| 17 | `send_unconfirmed`, `reaction_unconfirmed`, `edit_unconfirmed`, `delete_unconfirmed`, `upload_unconfirmed`, `create_unconfirmed` |
| 18 | `timeout` |
| 19 | `partial_result` |
| 20 | `no_account`, `team_required`, `account_signed_out`, `sign_in_cancelled`, `account_mismatch`, `account_unverified`, `config_invalid` |
| 21 | `slack_api_error` |
| 64 | Invalid syntax or option values, reported by Swift Argument Parser |
| 130 | `interrupted` |

Slack commands run in SlackRemote.app and can run concurrently. When Slack rate-limits a request, the helper retries it if the wait fits within the command's deadline.

Set `SLACK_REMOTE_CONFIG` to use a private config file at a different path. The file must be owned by the current user and exclude group and other permissions. Relative paths resolve from the CLI's working directory.

## Live events

Read each complete stdout line from [`watch`](commands/watch.md) as a JSON object. With `--exec`, the handler receives that line on stdin. Message lines have a boolean `backfill` field that is true for history and false for live delivery.

Watches scoped to named conversations replay messages after a reconnect or buffer overflow. Broader watches report `reconnect` or `overflow` gaps with the timestamp of the last event written for the workspace, or `null`. A `backfill_limit` gap means a conversation had more than 1,000 messages after the replay boundary in `since`. The replay keeps the newest 1,000 before applying filters. Gaps bypass filters and do not count toward `--count`.

`watch` exits 0 when it writes `--count N` events, or when `--for` elapses and no count was requested. If time runs out before a requested count, it exits 18 and includes `"result": {"matched": k}` in the stderr envelope. Ctrl-C exits 130. `--timeout` limits setup and the first connection.

## List results

`read`, `channels`, `members`, and `people` follow Slack's cursors until they exhaust the list or reach `--limit` or the deadline. `search` follows numbered pages. `pages` counts the list responses processed, including pages whose rows were all filtered out. Lookups for names and conversation metadata are separate calls.

| `stopReason` | `complete` | Meaning |
| --- | --- | --- |
| `end_of_list` | `true` | Slack reported the last page. |
| `boundary` | `true` | `read --since` exhausted the requested range. |
| `limit` | `false` | The command collected the requested number of rows before exhausting the list. |
| `deadline` | `false` | The command ran out of time while paging. |

A limit is a success. A paging deadline returns `partial_result` (19) with the available rows in the error envelope. Pass `--allow-partial` to receive the same result on stdout with exit status 0.

## Shell example

Keep the last processed Slack timestamp as a string and pass it to `--since`. The bound is exclusive. This example takes the timestamp as its first argument and prints the text of newer messages from the `notes` destination.

```sh
#!/bin/sh
set -eu

result=$(slack-remote read --dest notes --since "$1" --limit 100)
printf '%s\n' "$result" | jq -r '.result.messages[].text'
```

To read a thread, pass its parent timestamp with `--thread`. Check `result.stopReason` if your script needs every message in a range.
