# delete

Delete a Slack message you posted. For a threaded reply, use the reply's timestamp in `--ts`. Deleting a thread's parent leaves its replies in place under Slack's “This message was deleted.” placeholder.

```sh
slack-remote delete --dest notes --ts 1700000400.000300
```

Supply `--dest NAME` or both `--team T` and `--channel C`.

A successful result contains `team`, `conversation`, `ts` and `deleted: true`. A missing message gives `message_not_found`. A message from another author gives `not_message_author`, even for workspace admins. If Slack does not respond to the deletion request, the command returns `delete_unconfirmed`. Read the conversation or thread before retrying.

`--dry-run` verifies the conversation and authorship and shows the planned deletion. Use `--timeout S` to change the 15-second default.
