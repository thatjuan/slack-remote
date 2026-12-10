extension Guide {
    static let outputSection = GuideSection(id: "output", title: "Output and errors", body: #"""
    ```sh
    if result=$(slack-remote dest list); then
      printf '%s\n' "$result" | jq '.result.destinations'
    else
      exit_status=$?
      printf 'slack-remote exited %s\n' "$exit_status" >&2
    fi
    ```

    Check the exit status before parsing. Keep stdout and stderr separate. A successful command with a single result writes one JSON document to stdout.

    ```json
    {"ok":true,"command":"dest list","warnings":[],"result":{"destinations":{}}}
    ```

    A runtime failure writes one JSON document to stderr. `warnings`, `result` and `error.details` may be absent. Branch on `error.code`, never `error.message`. Use `jq -r '.error.code'` on the error document. Help, `instructions`, `--version`, and argument errors are plain text. `watch` streams JSON Lines on stdout.

    ```json
    {"ok":false,"command":"whoami","error":{"code":"team_required","message":"Several Slack workspaces are available. Supply --team.","details":{"teams":"T0123ABCD,T1234BCDE"}}}
    ```

    | Status | Codes | What the agent should do |
    | --- | --- | --- |
    | 0 | — | Success. |
    | 1 | `internal`, `not_implemented` | Stop and report the error. |
    | 10 | `helper_unavailable`, `helper_version_mismatch` | Run `open ~/Applications/SlackRemote.app`, wait 3 s, retry once. On a version mismatch, reinstall with the curl command below. |
    | 11 | `session_unavailable`, `network_unavailable` | Retry once after a few seconds. If it persists, ask the human to check the network or choose **Sign In Again…** in the SlackRemote menu. |
    | 13 | `destination_unreachable`, `unsupported_destination`, `message_not_found`, `file_not_found` | Fix the ID or destination name. For a `--thread` lookup, use the parent timestamp. For `--ts`, use the exact message's timestamp. For `file_not_found`, check the file ID and workspace. For `destination_unreachable`, inspect `error.details.reason` for `archived` or `not_a_member` when present. |
    | 14 | `rate_limited` | Wait `error.details.retryAfter` seconds if present, else 30 s, then retry. |
    | 15 | `unsafe_text`, `write_not_allowed`, `file_rejected`, `not_message_author` | Change the input. For `write_not_allowed`, ask the human before adding a destination. For `not_message_author`, tell the human only the signed-in user's messages can be edited or deleted. |
    | 16 | `policy_denied`, `approval_denied` | Blocked by SlackRemote settings or safe mode. Do not retry or route around it. For `policy_denied`, tell the human what was refused using `error.details` (`reason`, `team`, and `conversation` when present). For `approval_denied`, nothing was sent (`error.details.reason` is `denied` or `timeout`); do not retry unless the human asks. |
    | 17 | `send_unconfirmed`, `reaction_unconfirmed`, `edit_unconfirmed`, `delete_unconfirmed`, `upload_unconfirmed`, `create_unconfirmed` | The write may have happened. Before retrying, use `channels --team T` for channel creation or `read` for other writes. |
    | 18 | `timeout` | Retry with a larger `--timeout`, or for `watch` with `result.matched`, treat as “no match in time” if zero or an unmet count otherwise. |
    | 19 | `partial_result` | Rows are in the error envelope's `result`. Rerun with `--allow-partial` for a successful envelope with available rows, or a larger `--timeout` if you need all of them. |
    | 20 | `no_account`, `team_required`, `account_signed_out`, `sign_in_cancelled`, `account_mismatch`, `account_unverified`, `config_invalid` | For `team_required`, rerun with one `--team` from the comma-separated `error.details.teams`. For `account_signed_out` or `no_account`, a human must sign in. For `sign_in_cancelled`, `account_mismatch` or `account_unverified`, ask the human to check sign-in and the intended Slack identity. For `config_invalid`, report it. The config must be private (0600) valid JSON. |
    | 21 | `slack_api_error` | Report `error.details` (`method` and `error`). Do not retry unchanged. |
    | 64 | — | Usage error from argument parsing. Read the message and fix the command line. |
    | 130 | `interrupted` | The run was cancelled. |

    ```sh
    curl -fsSL https://raw.githubusercontent.com/thatjuan/slack-remote/main/scripts/get.sh | sh
    ```
    """#)
}
