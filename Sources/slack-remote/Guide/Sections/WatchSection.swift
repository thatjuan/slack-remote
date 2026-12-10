extension Guide {
    static let watchSection = GuideSection(id: "watch", title: "Live events and callbacks", body: #"""
    ```sh
    slack-remote watch [--team T] [--channel C ...] [--dest NAME ...] [--dm] [--mentions] [--all]
                       [--thread TS] [--since TS] [--from USER ...] [--ignore-self] [--include-cli-posts]
                       [--match REGEX] [--events message,edit,delete,reaction]
                       [--count N] [--for SECONDS] [--timeout SECONDS] [--exec COMMAND]
    ```

    Choose at least one scope. An event can match any selected scope and must pass every filter. `watch` blocks until the count, duration or Ctrl-C. Use `--count` and `--for` when waiting for an answer, or run the watch in the background for continuous monitoring.

    | Option | Effect |
    | --- | --- |
    | `--channel C` | Watch a conversation by ID. Requires `--team`. Repeat for more conversations. |
    | `--dest NAME` | Watch a saved destination in its configured workspace. Repeat for more destinations. |
    | `--dm` | Watch DMs, group DMs, and the self-DM. |
    | `--mentions` | Watch messages mentioning the signed-in user with Slack mention markup. |
    | `--all` | Watch every conversation the signed-in user belongs to. Use this scope on its own. |
    | `--team T` | Select the workspace for `--channel`, and restrict `--dm`, `--mentions`, and `--all`, which otherwise cover all active workspaces. |
    | `--thread TS` | Keep replies in the given thread and reactions to its parent message. Use exactly one `--channel` or `--dest` as the only scope. |
    | `--since TS` | Replay messages strictly after this timestamp before streaming live events. Use only `--channel` or `--dest` scopes, optionally with `--thread`. |
    | `--from USER` | Keep events from a user or bot ID. Use `me` for the signed-in user in each workspace. Repeat to allow more authors. |
    | `--ignore-self` | Drop events from the signed-in user. |
    | `--include-cli-posts` | Include recognized `send`, `reply` and `upload` posts. By default, the watch drops them. |
    | `--match REGEX` | Keep messages and edits whose text matches an ICU regular expression. Use `(?i)` for case-insensitive matches. |
    | `--events TYPES` | Keep the comma-separated types `message`, `edit`, `delete` or `reaction`. The default is `message`. |

    Read one JSON object per stdout line. Use `jq -c 'select(.type == "message") | {conversation, ts, user, text}'` to extract message fields. Changes include `conversationKind` and `conversationName`, which can be `null`. Conversation kinds are `channel`, `private_channel`, `dm`, `group_dm` and `self_dm`. A reaction's `itemTs` identifies the message it refers to, and `action` is `added` or `removed`.

    ```jsonl
    {"type":"message","team":"T0123ABCD","conversation":"C0123ABCD","conversationKind":"channel","conversationName":"ops","ts":"1700000001.000200","threadTs":"1700000000.000100","user":"U0123ABCD","userName":"Example Person","botId":null,"subtype":null,"text":"Ready","files":[],"fromSelf":false,"fromCli":false,"mentionsSelf":false,"backfill":true}
    {"type":"edit","team":"T0123ABCD","conversation":"C0123ABCD","conversationKind":"channel","conversationName":"ops","ts":"1700000001.000200","threadTs":"1700000000.000100","user":"U0123ABCD","userName":"Example Person","text":"Ready now","previousText":"Ready","fromSelf":false,"fromCli":false,"mentionsSelf":false}
    {"type":"delete","team":"T0123ABCD","conversation":"C0123ABCD","conversationKind":"channel","conversationName":"ops","ts":"1700000001.000200","threadTs":"1700000000.000100"}
    {"type":"reaction","team":"T0123ABCD","conversation":"C0123ABCD","conversationKind":"channel","conversationName":"ops","action":"added","reaction":"white_check_mark","itemTs":"1700000000.000100","user":"U0123ABCD","userName":"Example Person","fromSelf":false}
    {"type":"gap","team":"T0123ABCD","reason":"reconnect","since":"1700000000.000100"}
    ```

    Message lines use `backfill: true` for history and `backfill: false` for live delivery. History runs through the same filters and arrives in timestamp order within each workspace. Edits, deletes and reactions are live only. When `--include-cli-posts` is set, `fromCli: true` identifies tracked messages, edits and deletions.

    | Gap reason | Meaning and recovery |
    | --- | --- |
    | `reconnect` | A live connection was interrupted. For watches scoped only to `--channel` and `--dest`, the app replays messages from each conversation's highest emitted timestamp or the watch start time. With broad scopes, the app emits a gap for the workspace. |
    | `overflow` | The live event buffer filled. The app uses the same replay or gap behavior as for `reconnect`. |
    | `backfill_limit` | More than 1,000 messages followed the requested replay boundary. The app considers the newest 1,000 before filtering. Use history reads to recover missing messages if needed. |

    For a broad-scope gap, `since` is the last event timestamp emitted for that workspace, or `null`. For `backfill_limit`, `since` is the replay boundary. Gaps bypass filters and the count.

    - `--count N` requires a positive integer. Exit 0 after N matching live or backfilled events.
    - `--for SECONDS` starts after setup and requires a finite, positive duration. Exit 0 when it elapses without a requested count. If a count is still pending, exit 18 with `{"matched": k}` in the stderr envelope's `result`.
    - `--timeout SECONDS` limits setup and the first connection. It does not limit the running watch.
    - Ctrl-C exits 130. Errors use the stderr envelope.

    Use `--exec COMMAND` to run `/bin/sh -c COMMAND` once per event, including gaps. The JSON line goes to the handler's stdin. The handler inherits the CLI's environment and writes to the CLI's stdout and stderr. Feed text to the handler as data and keep the shell command fixed. Handlers run one at a time in delivery order. A nonzero exit prints a warning to stderr and the watch continues. A slow handler can overflow the buffer. Ctrl-C sends SIGINT to the running handler's process group.

    The handler receives `SLACK_REMOTE_EVENT_TYPE`, `SLACK_REMOTE_TEAM`, `SLACK_REMOTE_CONVERSATION`, `SLACK_REMOTE_TS`, `SLACK_REMOTE_THREAD_TS` and `SLACK_REMOTE_USER` from the event. Missing values are empty strings. Use the JSON `itemTs` for a reaction's target timestamp.

    ### Wait for a reply without a race

    Send the question as a parent message. Use its `ts` for both `--thread` and `--since` so fast replies are included in the replay. Add `--events message,reaction` to also accept a live reaction on the parent.

    ```sh
    post=$(slack-remote send --dest ops --text 'Deploy to prod?') &&
      ts=$(printf '%s\n' "$post" | jq -er .result.ts) &&
      slack-remote watch --dest ops --thread "$ts" --since "$ts" --from U0123ABCD --count 1 --for 3600
    ```

    ### Agent inbox

    Save the self-DM or a channel assigned to your agent as `inbox`. Have `my-agent` read the event line from stdin. Save each successfully handled message's timestamp so a restarted watch can replay later messages. Process one message per invocation so a failed handler leaves its message available for the next attempt. Make the handler safe to run again if it stops before saving the timestamp.

    ```sh
    state=~/.local/state/inbox.ts
    mkdir -p "${state%/*}"
    [ -s "$state" ] || date +%s.000000 > "$state"
    while true; do
      slack-remote watch --dest inbox --since "$(cat "$state")" --count 1 --for 60 \
        --exec '[ "$SLACK_REMOTE_EVENT_TYPE" = message ] || exit 0
                my-agent && echo "$SLACK_REMOTE_TS" > ~/.local/state/inbox.ts'
      sleep 5
    done
    ```

    ### DM and mention alerts

    ```sh
    slack-remote watch --dm --mentions --ignore-self
    ```

    ### Keyword monitoring

    ```sh
    slack-remote watch --dest ops --match '(?i)deploy failed|outage' --events message,edit
    ```

    ### Channel log

    ```sh
    slack-remote watch --dest ops --events message,edit,delete,reaction --include-cli-posts >> ops.jsonl
    ```
    """#)
}
