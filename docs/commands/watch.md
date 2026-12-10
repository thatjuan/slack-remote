# watch

Stream Slack events as JSON Lines. SlackRemote.app shares one live connection per workspace across running watches and filters events before writing them to the CLI.

```sh
slack-remote watch [--team T] [--channel C ...] [--dest NAME ...] [--dm] [--mentions] [--all]
                   [--thread TS] [--since TS] [--from USER ...] [--ignore-self] [--include-cli-posts]
                   [--match REGEX] [--events message,edit,delete,reaction]
                   [--count N] [--for SECONDS] [--timeout SECONDS] [--exec COMMAND]
```

## Scope and filters

Choose at least one scope. A conversation can match any of the selected scopes. Every filter must pass.

| Option | Effect |
| --- | --- |
| `--channel C` | Watch a conversation by ID. Requires `--team`. Repeat for more conversations. |
| `--dest NAME` | Watch a saved destination. Repeat for more destinations. |
| `--dm` | Watch direct messages, group DMs, and the self-DM. |
| `--mentions` | Watch messages containing a Slack mention of the signed-in user. |
| `--all` | Watch every conversation the signed-in user belongs to. Use this scope on its own. |
| `--thread TS` | Keep replies in the given thread and reactions to its parent message. Requires exactly one `--channel` or `--dest` as the only scope. |
| `--since TS` | Replay messages strictly after this timestamp before streaming live events. Use with `--channel` or `--dest`, optionally with `--thread`. |
| `--from USER` | Keep events from a user or bot ID. Use `me` for the signed-in user in each workspace. Repeat to allow more authors. |
| `--ignore-self` | Drop events from the signed-in user. |
| `--include-cli-posts` | Keep posts made with `send`, `reply`, and `upload`. By default, the watch drops recognized CLI posts. |
| `--match REGEX` | Keep messages and edits whose text matches an ICU regular expression. Use `(?i)` for case-insensitive matches. |
| `--events TYPES` | Keep the given comma-separated event types. The default is `message`. |

`--dm`, `--mentions`, and `--all` cover every active workspace. Use `--team` to restrict these scopes to one workspace. A saved destination always uses its configured workspace.

## Output and exit status

Stdout contains one compact JSON object per event. Read `type` to distinguish messages, edits, deletes, reactions and gaps. Each event includes the workspace ID. Changes also include the conversation ID, kind and name. The kinds are `channel`, `private_channel`, `dm`, `group_dm` and `self_dm`. Optional fields use `null`. When `--include-cli-posts` is set, `fromCli: true` identifies tracked messages, edits and deletions. Other deletions omit `fromCli`.

Every message line has `"backfill":true` for history or `"backfill":false` for live delivery. History uses the same filters as live delivery and returns messages in timestamp order within each workspace. Use `--thread` to recover replies to a particular thread. Edits, deletes, and reactions are live only.

When a watch uses only `--channel` and `--dest`, a reconnect or buffer overflow triggers a history replay from the highest timestamp emitted for each conversation. If the watch has emitted nothing for a conversation, it starts from the time the watch began. Watches that use `--dm`, `--mentions`, or `--all` report `reconnect` and `overflow` gaps. Their `since` field is the last event timestamp written for that workspace, or `null`.

If a replay would return more than 1,000 messages in a conversation, the watch emits a `backfill_limit` gap with the timestamp used to start the replay, then considers the newest 1,000 messages for filtering. Gaps bypass the filters.

- `--count N` exits 0 after N matching live or backfilled events. Gaps do not count.
- `--for SECONDS` starts timing after setup. It exits 0 when time elapses, or exits 18 with `{"matched": k}` in the stderr envelope's `result` if a requested count is still pending.
- `--timeout SECONDS` limits setup and the first connection. The default is 15 seconds.
- Ctrl-C exits 130. Errors use the usual stderr envelope.

## Run a command per event

`--exec COMMAND` runs `/bin/sh -c COMMAND` once per event, including gaps. The command receives the complete JSON line on stdin and inherits the CLI's environment. It also gets `SLACK_REMOTE_EVENT_TYPE`, `SLACK_REMOTE_TEAM`, `SLACK_REMOTE_CONVERSATION`, `SLACK_REMOTE_TS`, `SLACK_REMOTE_THREAD_TS`, and `SLACK_REMOTE_USER` from the event. Missing values are empty strings.

Commands run in order, one at a time, and write to the CLI's stdout and stderr. A nonzero exit prints a warning and the watch continues. A slow command can cause the watch buffer to overflow. Ctrl-C sends SIGINT to the running command's process group and interrupts the watch.

## Agent inbox

Save the self-DM or your agent's channel as `inbox`. Run the agent for each message and save its timestamp after the agent succeeds.

```sh
state=~/.local/state/inbox.ts
mkdir -p "${state%/*}"
while true; do
  slack-remote watch --dest inbox --since "$(cat "$state" 2>/dev/null || date +%s.000000)" \
    --exec '[ "$SLACK_REMOTE_EVENT_TYPE" = message ] || exit 0
            my-agent && echo "$SLACK_REMOTE_TS" > ~/.local/state/inbox.ts'
  sleep 5
done
```

`my-agent` reads the event line from stdin. If the watch stops before saving a message's timestamp, the next run replays that message. When the helper quits, the watch exits 10 with `helper_unavailable` and the loop starts again from the saved timestamp.

## Wait for a reply

```sh
ts=$(slack-remote send --dest ops --text "Deploy to prod?" | jq -r .result.ts)
slack-remote watch --dest ops --thread "$ts" --since "$ts" --from U012ABC --count 1 --for 3600
```

Add `--events message,reaction` to also accept a live reaction on the parent message.

## DM and mention alerts

Read DMs and mentions across signed-in workspaces. Pipe this to your alert handler.

```sh
slack-remote watch --dm --mentions --ignore-self
```

## Keyword monitoring

```sh
slack-remote watch --dest ops --match '(?i)deploy failed|outage' --events message,edit
```

## Channel log

```sh
slack-remote watch --dest ops --events message,edit,delete,reaction --include-cli-posts >> ops.jsonl
```
