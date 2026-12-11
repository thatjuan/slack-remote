<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/logo-slack-remote-dark.svg">
    <img alt="slack-remote" src="brand/logo-slack-remote-outlined.svg" width="420">
  </picture>
</p>

`slack-remote` reads and writes Slack through a signed-in Slack session inside SlackRemote.app. It works without the Slack desktop app or macOS Accessibility permission.

## Requirements

- macOS 14 or later on Apple silicon or Intel.
- SlackRemote.app running. It starts at login by default.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/thatjuan/slack-remote/main/scripts/get.sh | sh
```

The script downloads the latest release, checks its SHA-256 and code signature, and installs the universal CLI into `~/.local/bin`. It puts SlackRemote.app in `~/Applications` and launches it.

Run the same command to upgrade. Pipe it to `sh -s -- --prefix DIR` to put the CLI in `DIR/bin`. If the bin directory is missing from your `PATH`, the script prints the line to add to `~/.zshrc`.

To install by hand, download `slack-remote-<version>-macos.zip` and its `.sha256` file, check the zip with `shasum -a 256 -c`, then extract it. Copy `slack-remote` onto your `PATH`, move SlackRemote.app into `~/Applications`, and open it. [Latest release](https://github.com/thatjuan/slack-remote/releases/latest)

To uninstall, run `scripts/uninstall.sh` from a source checkout. Pass the same `--prefix DIR` if you used one during install. To remove the files by hand, turn off **Open at Login** in the SlackRemote menu, quit the app, and delete it and the CLI.

### Build from source

Use an Xcode toolchain with Swift 6 or later.

```sh
git clone https://github.com/thatjuan/slack-remote.git &&
cd slack-remote &&
scripts/install.sh
```

The installer builds and starts SlackRemote.app in `~/Applications` and installs the CLI into `~/.local/bin`. Pass `--prefix DIR` to put the CLI in `DIR/bin`. The installer uses ad hoc signing by default. Pass `--sign IDENTITY` to use a code-signing identity from your keychain.

## First run

Choose **Add Slack Account…** in the SlackRemote menu bar, or run `slack-remote accounts add --wait`. Sign in in the window that opens. While that window is open, SlackRemote appears in the Dock and shows **SlackRemote**, **Edit**, and **Window** menus. Close the window with **Done** to return to the menu bar app.

Run `slack-remote whoami` to verify the session and get the workspace ID. If you have signed in to several workspaces, use `slack-remote accounts list` to find the ID and pass it to `whoami --team`.

Use `slack-remote channels --team "$TEAM_ID"` to find a conversation ID, then save and use it as a named destination.

```sh
slack-remote dest add notes --team "$TEAM_ID" --channel "$CONVERSATION_ID"
slack-remote read --dest notes
```

Set `restrictWritesToDestinations` to `true` in `~/.config/slack-remote/config.json` to restrict writes to configured destinations. Keep the file private with mode `0600`.

SlackRemote checks each signed-in account every few hours and reloads Slack for it once a day to keep the session alive. If a session still expires, for example when a workspace limits how long sessions last, the account shows **Sign In Again…** in the SlackRemote menu.

## Sync across Macs

SlackRemote copies each account's Slack cookies through iCloud Keychain. Keychain encrypts them end to end with your Apple ID. The token and the browser's local storage stay on the Mac that created them. Another Mac rebuilds the session from the cookies.

**Sync Sessions with iCloud** in the SlackRemote menu is on by default. While it is checked, SlackRemote.app looks for changes about every 5 minutes, and also when the Mac wakes or you sign in. `slack-remote accounts sync` runs that pass once. The first time two Macs both have the same workspace, they keep the account that signed in more recently and drop the other copy.

If the two sessions are different Slack users, or this Mac has a workspace the other copy does not, both accounts stay and the pass reports a conflict. Uncheck the menu item to stop this Mac applying iCloud changes. The keychain items remain. Turn the item back on to catch up. An account you remove while sync is off comes back when you turn it on again, because the other Macs still have it.

Removing an account writes a tombstone the other Macs apply. SlackRemote deletes tombstones after 30 days, so a Mac that stays offline longer than that can sign the removed account back in when it returns. **Sign out of all sessions** in Slack ends the session on every Mac that has the account.

## Access rules

SlackRemote.app can restrict what `slack-remote` is allowed to read or write per workspace and per conversation:

- **Full Access** (default): reads and writes are allowed.
- **Read-Only**: reads work, and writes (`send`, `reply`, `react`, `upload`, including `--dry-run`) fail with `policy_denied`.
- **Locked**: reads and writes are denied, and the workspace is hidden from `accounts list`, `doctor`, implicit workspace selection, and broad `watch` scopes.
- **Conversation rules**: individual channels, private channels, groups, or DMs can be set to **Read-Only** (no writes) or **Blocked** (denied on explicit use, blocks `download` of files shared there, and filtered out of `channels`, `search`, and `watch`). The stricter of the workspace rule and conversation rule wins.

Change workspace access from each workspace's submenu in the SlackRemote menu bar, or open **Settings…** (`⌘,`) from the SlackRemote menu to manage workspaces and per-conversation rules. These rules guard against an agent's mistakes and overreach, not against a process running as the same macOS user, which could edit `settings.json` and relaunch the app.

## Safe mode

Turn on **Safe Mode** from the SlackRemote menu bar or the **Safe Mode** tab in **Settings…** (`⌘,`) to require approval before any write reaches Slack. While it is on, the menu bar icon changes to a shield and every `send`, `reply`, `react`, `upload`, and `accounts remove` command opens an approval panel showing the account, destination, and full text before sending (`--dry-run` never asks for approval). Denying, closing the panel, interrupting the CLI, or letting the approval timeout pass leaves Slack untouched and exits with status 16 (`approval_denied`) or 130 (`interrupted`).

## Activity log

SlackRemote.app records every command that runs through `slack-remote` in a private local SQLite database at `~/Library/Application Support/slack-remote/activity.sqlite`: time and duration, calling program and PID, workspace and user, conversation, summary, safe-mode approval decision, exit status or error code, request JSON, and write receipts. Reads record only counts (`Read 50 messages`), never message text, search matches, or member lists; writes record their own text.

Open **Activity Log…** from the SlackRemote menu bar (or the **Activity** tab in **Settings…**) to filter, search, inspect entries, change how long entries are kept (1 day to Forever, default 30 days), or clear the log. Agents cannot read or clear the log through the CLI, and you can inspect `activity.sqlite` directly with `sqlite3`.

## Commands

| Command | Purpose |
| --- | --- |
| [`instructions`](docs/commands/instructions.md) | Print a complete usage guide for agents |
| [`accounts`](docs/commands/accounts.md) | List, add, remove or sync signed-in accounts |
| [`doctor`](docs/commands/doctor.md) | Check SlackRemote.app and its Slack sessions |
| [`whoami`](docs/commands/whoami.md) | Identify the signed-in workspace and user |
| [`dest`](docs/commands/dest.md) | Save or list named destinations |
| [`read`](docs/commands/read.md) | Read conversation history or a thread |
| [`watch`](docs/commands/watch.md) | Stream matching Slack events as JSON Lines |
| [`channels`](docs/commands/channels.md) | List channel memberships, DMs or public channels |
| [`members`](docs/commands/members.md) | List members of a conversation |
| [`people`](docs/commands/people.md) | List people in a workspace |
| [`search`](docs/commands/search.md) | Search for messages or files |
| [`send`](docs/commands/send.md) | Post a message |
| [`reply`](docs/commands/reply.md) | Reply in a thread |
| [`react`](docs/commands/react.md) | Add an emoji reaction |
| [`upload`](docs/commands/upload.md) | Share a local file with a conversation or thread |
| [`download`](docs/commands/download.md) | Download a Slack file attachment to a local path |

Agents can run `slack-remote instructions` to learn the whole CLI in one read.

See the [scripting reference](docs/scripting.md) for JSON, exit statuses and a shell example. The [release validation matrix](docs/validation/matrix.md) records tested workflows.

## Limits

- SlackRemote uses Slack's web-client session and its Web API methods. Slack can change either.
- Slack's rate limits apply. The helper retries rate-limited requests when the delay fits within the command's deadline.
- Email sign-in with a confirmation code and Google sign-in passed testing in the embedded window. SAML, Okta and Enterprise Grid are unvalidated. [Sign-in validation](docs/validation/webkit-poc.md)
