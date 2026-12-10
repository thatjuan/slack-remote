extension Guide {
    static let readSection = GuideSection(id: "read", title: "Reading history and threads", body: #"""
    ```sh
    slack-remote read (--dest NAME | --team T --channel C) [--thread TS] [--since TS] [--until TS] [--limit N] [--allow-partial] [--timeout S]
    ```

    Read a conversation to get up to its newest `N` messages, oldest first. Add `--thread` with the parent `ts` to get up to the earliest `N` messages in that thread, parent first. A reply timestamp gives `message_not_found`. Thread reads also give that error if Slack omits the parent from the first page. Use `--limit` from 1 to 2,000, default 50.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","thread":null,"complete":true,"stopReason":"end_of_list","pages":1,"oldestTs":"1700000000.000100","newestTs":"1700000000.000100","readAt":"2023-11-14T22:13:21Z","messages":[{"ts":"1700000000.000100","user":"U0123ABCD","text":"Build ready","threadTs":null,"files":[],"reactions":[{"name":"white_check_mark","count":1,"reacted":true}]}]}
    ```

    `thread` is `null` for conversation history. `oldestTs` and `newestTs` are `null` when no messages were returned. Use `jq -r '.result.messages[].text'` for text or `jq -r '.result.newestTs // empty'` for the last timestamp.

    | Message field | Meaning |
    | --- | --- |
    | `ts`, `threadTs`, `replyCount` | Message ID, parent ID, and reply count on a thread parent. A parent's `threadTs`, when present, equals its `ts`. Unavailable thread fields are `null`. |
    | `user`, `userName`, `botId`, `subtype` | Author ID, display label, bot ID and Slack subtype. Unavailable fields are `null`. |
    | `text`, `edited` | Stored Slack mrkdwn and whether Slack supplied edit metadata. |
    | `files` | Attachments with `id` and optional `name`, `title`, `mimetype`, `size` in bytes and `permalink`. Pass a file `id` to `download`. |
    | `reactions` | Each has `name`, total `count` and `reacted`, which reports whether Slack included the signed-in user among the reactors. |

    ```sh
    slack-remote download [--team T] --file F --out PATH [--force] [--max-size BYTES] [--timeout S]
    ```

    Download a Slack file attachment to `PATH` (`~` is expanded; the parent directory must exist). Without `--force`, an existing file or symlink fails with `file_rejected` (`exists`). The default size cap is 50,000,000 bytes (1 to 1,000,000,000 with `--max-size`). External files and canvases fail with `not_downloadable`, and files shared in a Blocked conversation fail with `policy_denied`.

    Check `complete` and `stopReason` for `read`, `channels`, `members`, `people` and `search`. `pages` counts responses processed, even pages with no accepted rows. Name and metadata lookups are separate calls.

    | `stopReason` | `complete` | Meaning |
    | --- | --- | --- |
    | `end_of_list` | `true` | Slack reported the last page. |
    | `boundary` | `true` | `read --since` exhausted the requested range. |
    | `limit` | `false` | The command reached the row limit before exhausting the range. This is a success. |
    | `deadline` | `false` | Paging ran out of time. Pass `--allow-partial` to return the available rows on stdout with exit 0. Otherwise, the paging error (exit 19) carries them on stderr. |

    To read only what arrived since your last complete, processed batch, reuse its last `ts`. Keep the old checkpoint when no new rows arrive. If the result is incomplete, finish the range before advancing the checkpoint. Increase the limit or use `--until` with the oldest returned `ts` to fetch the earlier part of a conversation range.

    ```sh
    last_ts=1700000000.000100
    result=$(slack-remote read --dest ops --since "$last_ts" --limit 200) &&
      printf '%s\n' "$result" | jq -r '.result.messages[] | [.ts, .text] | @tsv'
    ```
    """#)
}
