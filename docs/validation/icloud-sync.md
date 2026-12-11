# iCloud sync

Live checks for session sync, run on 2026-12-10 with main-mac (Mac A) and jmbp (Mac B), both macOS 27 on the same Apple ID with iCloud Keychain on. Both ran a universal build of this branch from `build-app.sh --sign "Developer ID Application: Juan Jaramillo (D6X5HPDXAG)" --profile <SlackRemote Helper Developer ID profile>`, installed over 2.5.0 on main-mac and 2.4.0 on jmbp.

## First run with duplicates

Both Macs already have GIF Monger signed in separately. After `accounts sync` on both, each Mac has exactly one GIF Monger account, with the same account ID, and `whoami --team T02R8SSJGCU` succeeds on both.

Result: passed. Before sync, the Macs held five shared workspaces (GIF Monger, Altumo, Orama, Primaltrust, Ascend Technologies) under ten different account IDs. main-mac's copy won for four workspaces and jmbp's for Altumo. After the passes, both Macs listed the same five account IDs, and `doctor` and `whoami --team T02R8SSJGCU` succeeded on both. main-mac's signed-out Jaramillo account was offered to jmbp, failed verification there as expected, and was not added.

The first attempt found two bugs, both fixed on this branch:

- Import verification compared `auth.test`'s `team` (the workspace name) with the team ID, so every import was rejected as the wrong user. It now compares `team_id`.
- The Mac whose copy lost removed its account as soon as it saw the tombstone, and imported the winner only on a later pass. With the first bug, main-mac lost its Altumo account. A tombstone now replaces the local account with the live item that covers the same workspaces, and removes it only after that item verifies.

## Remove

`accounts remove` on Mac A. Within 5 minutes, or after `accounts sync`, Mac B no longer lists the account.

Result: passed. `accounts remove` for GIF Monger on main-mac at 21:50:16. jmbp's next pass, about 50 seconds later, removed it.

## Fresh sign-in

Sign in on Mac A. Mac B lists the account as active, and `read --team T02R8SSJGCU --channel D05UY0YGU85 --limit 1` works there without Mac B opening a sign-in window.

Result: passed. Signed in to GIF Monger on main-mac as a new account. jmbp's next pass imported it, and `read --team T02R8SSJGCU --channel D05UY0YGU85 --limit 1` returned a message there with no sign-in window.

## Both Macs in use

For one hour, run `read` on the self-DM from both Macs every 10 minutes, and `send` one message to the self-DM from each. Note whether Slack signs either Mac out.

Result: passed. From 21:57 to 22:57 both Macs used the same synced GIF Monger session. Each sent one message to the self-DM at 21:57, and all seven reads on each Mac succeeded. Slack signed neither Mac out, and `doctor` passed for every synced workspace on both afterwards.

## Toggle off

Turn sync off on Mac B and remove the account on Mac A. Mac B keeps the account until sync is turned back on.

Result: skipped, to avoid removing a signed-in account again. The behaviour is covered by unit tests only.

## No secrets in logs

`log show --predicate 'subsystem == "com.thatjuan.slack-remote.helper"' --last 1h` contains no cookie values or tokens.

Result: passed. On both Macs, four hours of helper logs named only account IDs, team IDs and cookie names. A search for `xox` tokens, encoded cookie values and 64-character hex digests found nothing.
