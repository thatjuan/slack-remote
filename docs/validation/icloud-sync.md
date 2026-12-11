# iCloud sync

Live checks for session sync. Each step is pending until a Developer ID provisioning profile for `com.thatjuan.slack-remote.helper` exists and two Macs on the same Apple ID can run a build signed with that profile.

## First run with duplicates

Pending.

Both Macs already have GIF Monger signed in separately. After `accounts sync` on both, each Mac has exactly one GIF Monger account, with the same account ID, and `whoami --team T02R8SSJGCU` succeeds on both.

Result:

## Remove

Pending.

`accounts remove` on Mac A. Within 5 minutes, or after `accounts sync`, Mac B no longer lists the account.

Result:

## Fresh sign-in

Pending.

Sign in on Mac A. Mac B lists the account as active, and `read --team T02R8SSJGCU --channel D05UY0YGU85 --limit 1` works there without Mac B opening a sign-in window.

Result:

## Both Macs in use

Pending.

For one hour, run `read` on the self-DM from both Macs every 10 minutes, and `send` one message to the self-DM from each. Note whether Slack signs either Mac out.

Result:

## Toggle off

Pending.

Turn sync off on Mac B and remove the account on Mac A. Mac B keeps the account until sync is turned back on.

Result:

## No secrets in logs

Pending.

`log show --predicate 'subsystem == "com.thatjuan.slack-remote.helper"' --last 1h` contains no cookie values or tokens.

Result:
