# accounts

```sh
slack-remote accounts list [--timeout SECONDS]
slack-remote accounts add [--wait] [--timeout SECONDS]
slack-remote accounts remove ACCOUNT_ID [--timeout SECONDS]
```

`list` returns the accounts stored in SlackRemote.app. Each account has an `id`, a `state` of `active` or `signedOut`, and a `teams` array. Each team has an `id`, `name`, `url`, `user` and `userName`.

`add` opens a sign-in window and returns `{"opened": true}`. With `--wait`, it returns once the window records an account and includes the workspace IDs in `added`. The default timeout is 300 seconds. Closing the window before sign-in returns `sign_in_cancelled` with exit status 20.

While the sign-in window is open, SlackRemote appears in the Dock and shows **SlackRemote**, **Edit**, and **Window** menus. When you close the window, the app returns to the menu bar. To restore a signed-out account, choose **Sign In Again…** for that account in the SlackRemote menu.

`remove` removes the account and its browser profile from this Mac without asking for confirmation. Pass the account ID from `accounts list`. An unknown ID returns `no_account` with exit status 20.
