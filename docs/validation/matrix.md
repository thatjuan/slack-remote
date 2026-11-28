# 2.0 release validation

Ran the installed SlackRemote.app and CLI on main-mac on 2026-11-28 with macOS 27.2.1 and Swift 6.4.2. Slack desktop stayed quit. The two write destinations pointed to GIF Monger's `#slack-remote` channel and Juan's self-DM. The private config enabled `restrictWritesToDestinations`. Every fixture message began with `slack-remote test`. Altumo and Jaramillo were read-only.

| # | Area | Command or action | Expected | Outcome | Note |
| --- | --- | --- | --- | --- | --- |
| 1 | Build | `swift build`, `swift test`, `git diff --check` | All pass | Pass | The debug build and 72 Swift Testing tests passed. |
| 2 | Install | `scripts/install.sh`, `slack-remote --version` | Helper running and CLI reports `2.0.0` | Pass | The ad hoc release installed at the default paths. Strict signature verification passed and the installed CLI matched the bundled copy. |
| 3 | Environment | `doctor` | Helper, accounts and session checks pass | Pass | All five checks passed, including one session check per workspace. |
| 4 | Environment | `doctor` via `ssh user@main-mac` | Same checks pass from SSH | Pass | The authenticated SSH shell returned all five passing checks. |
| 5 | Environment | `doctor` while main-mac is locked | Same checks pass while locked | pending (needs Juan) | Juan deferred the screen lock. |
| 6 | Environment | Slack desktop quit | Commands work with only SlackRemote.app running | Pass | No Slack desktop process was running before install or at the boundaries of the command groups. |
| 7 | Concurrency | Concurrent `read` calls for `slack-remote` and `juan` | Both return the requested conversation | Pass | Returned seven channel messages and three self-DM messages, in chronological order with unique timestamps. |
| 8 | Cancellation | Ctrl-C during `read --limit 2000` | Exit 130 with `interrupted` | Pass | SIGINT returned one error document on stderr. A subsequent `doctor` passed all checks. |
| 9 | Accounts | `accounts list` | Three active workspaces | Pass | GIF Monger, Altumo and Jaramillo were active. |
| 10 | Accounts | `accounts add --wait`, then remove the throwaway account | Add returns the workspace ID and remove drops the profile | pending (needs Juan) | Juan deferred the throwaway sign-in. An earlier run verified adding a third workspace. [Typed call validation](typed-calls.md) |
| 11 | Accounts | Run a command for a signed-out account, then choose **Sign In Again…** | Exit 20 with `account_signed_out`. Sign-in restores the session. | pending (needs Juan) | Requires the throwaway account. |
| 12 | Read | `whoami` with and without `--team` | Each team resolves, and an ambiguous selection fails | Pass | All three IDs resolved. GIF Monger returned Juan and the expected self-DM ID. The command without `--team` returned `20 / team_required`. |
| 13 | Read | `read` history, `--thread`, `--since` and `--until` | Ordered history, parent first for threads, exclusive bounds | Pass | Returned the known parent and reply. `--since` returned two newer messages and `--until` returned three older messages. |
| 14 | Read | `channels` with `--source member` and `--source all --include-archived` | Memberships and public directory resolve, including cursor paging | Pass | GIF Monger returned 50 memberships and 17 public channels. Altumo memberships spanned two pages. |
| 15 | Read | `members` for both destinations and `people --include-bots --include-deleted` | The lists contain the expected user | Pass | Juan appeared in both conversations and in the workspace list of 30 users. |
| 16 | Read | `search` for messages and files | Results match the scope, and numbered pages advance | Pass | Combined destination, author and link filters returned the matching channel fixture. File search found the prior upload. A separate search returned 120 distinct matches across two pages. |
| 17 | Scripting | `scripts/check-json.sh slack-remote` | Exactly one success envelope per command | Pass | The script passed against the installed CLI with three active workspaces. |
| 18 | Write | `send`, `reply`, `react` and `upload` with `--dry-run` for both destinations | Return plans without changing Slack | Pass | Each plan named the expected destination and user. History, thread messages and reactions matched before and after. |
| 19 | Write | The four write commands in `slack-remote` | Receipts match the channel and thread | Pass | Read back parent `1795898290.798299`, reply `1795898291.251309`, broadcast reply `1795898293.316139` and file `F0CMHRSQMCK`. A repeated reaction returned `alreadyReacted: true` and the thread showed one reaction from Juan. |
| 20 | Write | The four write commands in `juan` | Receipts match the self-DM and thread | Pass | Read back parent `1795898295.827469`, reply `1795898296.293329` and threaded file `F0CMTPTKT9S`. A repeated reaction returned `alreadyReacted: true` and the thread showed one reaction from Juan. |
| 21 | Write | Text rules | Refuse unsafe text and permit broadcast opt-in for messages | Pass | Dry runs rejected empty and whitespace-only text, 4,001 characters, a control character, a slash command, a reaction shortcut, broadcast mentions, an invalid emoji name and a broadcast upload caption. The opted-in send plan accepted a tab, a newline and `@here`. |
| 22 | Write | `dest add`, `dest list`, then `send` to `C067QL95R0V` | The allowlist includes only the two fixture destinations | Pass | The saved aliases resolved to the expected IDs. The outside write returned `15 / write_not_allowed`. |
| 23 | Rate limit | 60 history reads with four concurrent callers | Honor Slack's retry delay within the command deadline | Skip | All 60 reads succeeded. The slowest took 1.1 seconds. The run produced no observable rate limit. Automated tests cover HTTP 429, Slack's `ratelimited` error and a retry delay past the deadline. |
| 24 | Package | `scripts/package.sh` | Universal 2.0.0 archive with a valid checksum | Pass | The ad hoc archive passed strict signature and SHA-256 verification. Both slices of each executable declared macOS 14.0. SwiftPM emitted an x86_64 deprecation warning on the build host. |
| 25 | Docs | Compare the README and command pages with `--help` | Commands and flags match | Pass | All 13 commands and five subcommands matched the installed CLI. |

For a signed release, `scripts/build-app.sh` uses the Developer ID Application identity when `codesign` signs the CLI and app. When packaging with `--notarize PROFILE`, `notarytool submit` uses the stored credentials for that profile. The ad hoc package run stopped short of release signing and notarization.

Earlier validation covers [WebKit sign-in](webkit-poc.md), [unread state and search modifiers](v2-read.md) and [write behavior and the drafts decision](v2-write.md).
