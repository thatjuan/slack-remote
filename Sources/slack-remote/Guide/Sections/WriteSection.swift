extension Guide {
    static let writeSection = GuideSection(id: "write", title: "Posting safely", body: #"""
    - Writes appear as the human. Post only what the human asked for or clearly expects.
    - Edit or delete only messages from the signed-in account, and only when the human asks.
    - Create channels only when the human asks.
    - Test with `--dry-run` first when unsure of a destination. It runs preflight without posting.
    - Never pass `--allow-broadcast` for `@here`, `@channel` or `@everyone` unless the human explicitly asked for it.
    - Exit 17 means the write may have happened. Verify before retrying (see `output`).
    - `policy_denied` (exit 16) means the human restricted this workspace or conversation in SlackRemote. Do not retry, do not look for another route to the same conversation, and tell the human what was refused using `.error.details`.
    - With safe mode on (check `safe_mode` in `doctor`), writes (`send`, `reply`, `react`, `edit`, `delete`, `upload`, `create-channel`, `accounts remove`) wait for the human to approve them in SlackRemote. This wait is separate from `--timeout`. Set your shell timeout longer than the approval timeout. `--dry-run` skips approval.
    - `approval_denied` (exit 16) means the human said no or did not answer before the approval timeout (`error.details.reason` is `denied` or `timeout`). Nothing was sent; do not retry unless the human asks.
    - Prefer replying in a thread with `reply --thread PARENT_TS` to adding top-level noise.

    ```sh
    slack-remote send (--dest NAME | --team T --channel C) --text TEXT [--allow-broadcast] [--dry-run] [--timeout S]
    slack-remote reply (--dest NAME | --team T --channel C) --thread TS --text TEXT [--also-send-to-channel] [--allow-broadcast] [--dry-run] [--timeout S]
    slack-remote react (--dest NAME | --team T --channel C) --ts TS --emoji NAME [--dry-run] [--timeout S]
    slack-remote edit (--dest NAME | --team T --channel C) --ts TS --text TEXT [--allow-broadcast] [--dry-run] [--timeout S]
    slack-remote delete (--dest NAME | --team T --channel C) --ts TS [--dry-run] [--timeout S]
    slack-remote upload (--dest NAME | --team T --channel C) --file PATH [--text TEXT] [--thread TS] [--max-size BYTES] [--dry-run] [--timeout S]
    slack-remote create-channel --team T --name NAME [--private] [--dry-run] [--timeout S]
    ```

    Use 1–4,000 characters for a message or upload caption. `unsafe_text` rejects blank text, control characters except tabs and newlines, text starting with `/` after trimming, a standalone reaction shortcut like `+:tada:`, and invalid `:emoji:` names. Emoji names use lowercase letters, digits, underscores, plus signs, apostrophes and hyphens. Tokens inside URLs are exempt from the emoji syntax check. Raw broadcast mentions and their Slack forms (`<!here>`, `<!channel>`, `<!everyone>`) are blocked unless explicitly allowed. Upload captions always block broadcasts.

    Use Slack mrkdwn for formatting.

    | Write | Result |
    | --- | --- |
    | `*bold*`, `_italic_`, `~strike~` | Bold, italic, strikethrough |
    | `` `code` `` or a fenced block with three backticks | Inline code or a code block |
    | `<@U0123ABCD>`, `<#C0123ABCD>` | User mention or channel link |
    | `:emoji:` | Emoji shortcode |

    Write `<https://x|label>` for a labeled link. Markdown `**bold**` and `[label](url)` do not render as bold and a labeled link in Slack mrkdwn.

    Review `.result.plan[]` from a dry run. The app checks the account, allowlist and input, plus the conversation when supplied. A reply or threaded upload also checks the parent. Slack checks the target message and emoji availability when adding a reaction.

    ```json
    {"dryRun":true,"team":"T0123ABCD","conversation":"C0123ABCD","conversationName":"ops","account":{"user":"U0123ABCD","userName":"Example Person"},"plan":["post message (10 characters)"]}
    ```

    `send` posts to the main conversation. Use `| jq -r .result.ts` to get the new message ID after success.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","sent":true,"ts":"1700000000.000100"}
    ```

    `reply` posts under the message in `--thread`. Add `--also-send-to-channel` to also share the reply in the main timeline. Use `.result.ts` for the reply ID and `.result.thread` for the parent.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","thread":"1700000000.000100","sent":true,"ts":"1700000001.000200"}
    ```

    `react` adds an emoji by name without colons. Pass the timestamp of the exact message, including a reply's timestamp for a reply. If the signed-in user already reacted with that emoji, the command succeeds with `.result.alreadyReacted` set to `true`.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","ts":"1700000001.000200","emoji":"white_check_mark","reacted":true,"alreadyReacted":false}
    ```

    `edit` replaces the full message text. Both `edit` and `delete` take the message's own timestamp, including for replies. Their dry runs verify authorship.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","ts":"1700000001.000200","edited":true}
    ```

    `delete` removes one message. Deleting the parent of a thread leaves its replies under “This message was deleted.”

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","ts":"1700000000.000100","deleted":true}
    ```

    `upload` shares a nonempty, readable regular file. Pass the parent timestamp to share it in a thread. The default size cap is 50,000,000 bytes. Set `--max-size` from 1 to 1,000,000,000 bytes. Use a filename that does not begin with a dot and contains no slash, colon, backslash or control character. Symlinks are refused.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","thread":null,"fileId":"F0123ABCD","fileName":"report.pdf","size":24576,"ts":"1700000002.000300"}
    ```

    Keep `.result.fileId` to identify the file. If Slack confirms the upload but the share message's `ts` is still unavailable after up to five seconds of polling, the command succeeds with `ts: null` and a `share_pending` warning. Check the conversation for the share before using a message timestamp.

    `create-channel` requires `--team` and a name of 1–80 characters from `a-z`, `0-9`, `_` or `-`. Use `--private` for a private channel. `restrictWritesToDestinations` blocks creation. A dry run has `conversation: null`. Use `.result.conversation` as the new channel ID.

    ```json
    {"team":"T0123ABCD","conversation":"C0123ABCD","name":"incident-42","private":true,"created":true}
    ```
    """#)
}
