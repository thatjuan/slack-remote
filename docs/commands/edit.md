# edit

Replace the entire text of a Slack message you posted. For a threaded reply, use the reply's timestamp in `--ts`.

```sh
slack-remote edit --dest notes --ts 1700000400.000300 --text "Corrected text"
```

Supply `--dest NAME` or both `--team T` and `--channel C`. The replacement text follows the same rules as `send`, including `--allow-broadcast` for here, channel and everyone mentions.

A successful result contains `team`, `conversation`, `ts` and `edited: true`. A missing message gives `message_not_found`. A message from another author gives `not_message_author`. If Slack does not respond to the edit request, the command returns `edit_unconfirmed`. Read the message before retrying.

`--dry-run` verifies the conversation and authorship and shows the planned edit. Use `--timeout S` to change the 15-second default.
