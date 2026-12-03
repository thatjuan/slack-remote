# watch

Stream Slack events as JSON Lines. SlackRemote.app shares one live connection per workspace across running watches and filters events before writing them to the CLI.

```sh
slack-remote watch [--team T] [--channel C ...] [--dest NAME ...] [--dm] [--mentions] [--all]
                   [--thread TS] [--from USER ...] [--ignore-self] [--include-cli-posts]
                   [--match REGEX] [--events message,edit,delete,reaction]
                   [--count N] [--for SECONDS] [--timeout SECONDS]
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
| `--from USER` | Keep events from a user or bot ID. Use `me` for the signed-in user in each workspace. Repeat to allow more authors. |
| `--ignore-self` | Drop events from the signed-in user. |
| `--include-cli-posts` | Keep posts made with `send`, `reply`, and `upload`. By default, the watch drops recognized CLI posts. |
| `--match REGEX` | Keep messages and edits whose text matches an ICU regular expression. Use `(?i)` for case-insensitive matches. |
| `--events TYPES` | Keep the given comma-separated event types. The default is `message`. |

`--dm`, `--mentions`, and `--all` cover every active workspace. Use `--team` to restrict these scopes to one workspace. A saved destination always uses its configured workspace.

## Output and exit status

Stdout contains one compact JSON object per event. Read `type` to distinguish messages, edits, deletes, reactions and gaps. Each event includes the workspace ID. Changes also include the conversation ID, kind and name. The kinds are `channel`, `private_channel`, `dm`, `group_dm` and `self_dm`. Optional fields use `null`. Message and edit lines include `fromCli`, which identifies recognized CLI posts when `--include-cli-posts` is enabled.

A `gap` line has a `reason` of `reconnect` or `overflow`, and `since` holds the last event timestamp written for the workspace, or `null`. Gaps bypass the filters and may indicate missed events.

- `--count N` exits 0 after N matching events. Gaps do not count.
- `--for SECONDS` starts timing after setup. It exits 0 when time elapses, or exits 18 with `{"matched": k}` in the stderr envelope's `result` if a requested count is still pending.
- `--timeout SECONDS` limits setup and the first connection. The default is 15 seconds.
- Ctrl-C exits 130. Errors use the usual stderr envelope.

## Agent inbox

Save the self-DM or your agent's channel as `inbox`. Pipe messages to the agent and use `slack-remote reply` for responses. The watch drops recognized CLI posts by default to keep replies from retriggering the agent.

```sh
slack-remote watch --dest inbox | jq --unbuffered -c 'select(.type == "message")'
```

## Wait for a reply

```sh
ts=$(slack-remote send --dest ops --text "Deploy to prod?" | jq -r .result.ts)
slack-remote watch --dest ops --thread "$ts" --from U012ABC --count 1 --for 3600
```

Add `--events message,reaction` to accept a reply or a reaction on the parent message.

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
