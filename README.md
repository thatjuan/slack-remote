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

If a session expires, choose **Sign In Again…** for that account in the SlackRemote menu.

## Access rules

SlackRemote.app can restrict what `slack-remote` is allowed to read or write per workspace and per conversation:

- **Full Access** (default): reads and writes are allowed.
- **Read-Only**: reads work, and writes (`send`, `reply`, `react`, `edit`, `delete`, `upload`, `create-channel`, including `--dry-run`) fail with `policy_denied`.
- **Locked**: reads and writes are denied, and the workspace is hidden from `accounts list`, `doctor`, implicit workspace selection, and broad `watch` scopes.
- **Conversation rules**: individual channels, private channels, groups, or DMs can be set to **Read-Only** (no writes) or **Blocked** (denied on explicit use, blocks `download` of files shared there, and filtered out of `channels`, `search`, and `watch`). The stricter of the workspace rule and conversation rule wins.

Change workspace access from each workspace's submenu in the SlackRemote menu bar, or open **Settings…** (`⌘,`) from the SlackRemote menu to manage workspaces and per-conversation rules. These rules guard against an agent's mistakes and overreach, not against a process running as the same macOS user, which could edit `settings.json` and relaunch the app.

## Safe mode

Turn on **Safe Mode** from the SlackRemote menu bar or the **Safe Mode** tab in **Settings…** (`⌘,`) to require approval before any write reaches Slack. While it is on, the menu bar icon changes to a shield and every `send`, `reply`, `react`, `edit`, `delete`, `upload`, `create-channel`, and `accounts remove` command opens an approval panel. The panel shows the account, action, and any destination or message text. `--dry-run` skips approval. Denying, closing the panel, interrupting the CLI, or letting the approval timeout pass leaves Slack untouched and exits with status 16 (`approval_denied`) or 130 (`interrupted`).

## Activity log

SlackRemote.app records every command that runs through `slack-remote` in a private local SQLite database at `~/Library/Application Support/slack-remote/activity.sqlite`: time and duration, calling program and PID, workspace and user, conversation, summary, safe-mode approval decision, exit status or error code, request JSON, and write receipts. Reads record only counts (`Read 50 messages`), never message text, search matches, or member lists; writes record their own text.

Open **Activity Log…** from the SlackRemote menu bar (or the **Activity** tab in **Settings…**) to filter, search, inspect entries, change how long entries are kept (1 day to Forever, default 30 days), or clear the log. Agents cannot read or clear the log through the CLI, and you can inspect `activity.sqlite` directly with `sqlite3`.

## Commands

| Command | Purpose |
| --- | --- |
| [`instructions`](docs/commands/instructions.md) | Print a complete usage guide for agents |
| [`accounts`](docs/commands/accounts.md) | List, add or remove signed-in accounts |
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
| [`edit`](docs/commands/edit.md) | Replace the text of your own message |
| [`delete`](docs/commands/delete.md) | Delete your own message |
| [`upload`](docs/commands/upload.md) | Share a local file with a conversation or thread |
| [`create-channel`](docs/commands/create-channel.md) | Create a public or private channel |
| [`download`](docs/commands/download.md) | Download a Slack file attachment to a local path |

Agents can run `slack-remote instructions` to learn the whole CLI in one read.

See the [scripting reference](docs/scripting.md) for JSON, exit statuses and a shell example. The [release validation matrix](docs/validation/matrix.md) records tested workflows.

## Limits

- SlackRemote uses Slack's web-client session and its Web API methods. Slack can change either.
- Slack's rate limits apply. The helper retries rate-limited requests when the delay fits within the command's deadline.
- Email sign-in with a confirmation code and Google sign-in passed testing in the embedded window. SAML, Okta and Enterprise Grid are unvalidated. [Sign-in validation](docs/validation/webkit-poc.md)
