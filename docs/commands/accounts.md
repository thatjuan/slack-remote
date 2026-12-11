# accounts

```sh
slack-remote accounts list [--timeout SECONDS]
slack-remote accounts add [--wait] [--timeout SECONDS]
slack-remote accounts remove ACCOUNT_ID [--timeout SECONDS]
slack-remote accounts sync [--timeout SECONDS]
```

`list` returns the accounts stored in SlackRemote.app. Each account has an `id`, a `state` of `active` or `signedOut`, and a `teams` array. Each team has an `id`, `name`, `url`, `user` and `userName`.

`add` opens a sign-in window and returns `{"opened": true}`. With `--wait`, it returns once the window records an account and includes the workspace IDs in `added`. The default timeout is 300 seconds. Closing the window before sign-in returns `sign_in_cancelled` with exit status 20.

While the sign-in window is open, SlackRemote appears in the Dock and shows **SlackRemote**, **Edit**, and **Window** menus. When you close the window, the app returns to the menu bar. To restore a signed-out account, choose **Sign In Again…** for that account in the SlackRemote menu.

`remove` removes the account and its browser profile from this Mac without asking for confirmation. Pass the account ID from `accounts list`. An unknown ID returns `no_account` with exit status 20.

`sync` runs one iCloud Keychain pass and returns the accounts that were imported, updated, removed, or exported, plus any conflicts. The default timeout is 60 seconds. `status` is `on`, `off`, or `unavailable`, and every status exits 0. When `status` is not `on`, `detail` says why: sync is turned off in the SlackRemote menu, this build cannot use iCloud Keychain, or iCloud Keychain is unavailable. Locked workspaces are left out of the arrays and out of `conflicts`.

```json
{"status":"on","imported":["00000000-0000-4000-8000-000000000001"],"updated":[],"removed":[],"exported":[],"conflicts":[{"team":"T0123ABCD","reason":"different_user"}]}
```
