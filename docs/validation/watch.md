# Live watch validation

On December 2, 2026, a signed SlackRemote.app probe used the GIF Monger browser profile to call `rtm.connect` with `batch_presence_aware=1` and `presence_sub=false`. The resulting websocket received `hello` within the probe's 15-second connection window.

Live tests ran on jmbp in GIF Monger, using #slack-remote and the self-DM.

| Check | Observed result |
| --- | --- |
| Receive a CLI post with `--include-cli-posts` | The line was available within 0.01 s of `send` returning. It had the receipt timestamp and `"fromCli":true`. The watch exited 0. |
| Watch a saved self-DM destination with `--count 1` | One message from the Slack desktop app arrived, with `"conversationKind":"self_dm"`, `"fromSelf":true`, and `"fromCli":false`. The watch exited 0 about 0.24 s after the send click. |
| Drop CLI posts by default | A second watch on the same channel wrote no lines for the post and exited 18 after 5.90 s including setup. Its stderr result was `{"matched":0}`. |
| Count a thread reply and a reaction on the parent | Both lines were available within 0.01 s of their write commands returning. The `--count 2` watch exited 0 after 1.72 s including setup. |
| Expire `--for 5 --count 1` with no traffic | The watch wrote no lines and exited 18 after 5.41 s including setup, with `{"matched":0}` in the stderr result. |
| Share a socket between two watches | Both watches overlapped and exited 0 after 2.66 s and 4.66 s. The signed helper logged one socket open and one close, 59.99 s after the second watch exited. |
| Interrupt a running watch | SIGINT returned the `interrupted` envelope and exit 130. |
| Disconnect and restore Wi-Fi | Pending a manual run with Juan. The fake-socket test covers `goodbye`, one reconnect gap, and continued delivery. |

## History replay and callbacks

On December 2, 2026, the signed CLI and helper ran these checks in GIF Monger #slack-remote on jmbp.

| Check | Observed result |
| --- | --- |
| Replay three messages with `--since` and `--count 3` | Three posts made from Slack desktop appeared in timestamp order with `"backfill":true`. The watch exited 0 in 0.74 s. |
| Start a thread watch after the reply was posted | The watch used the parent timestamp for both `--thread` and `--since`. With `--include-cli-posts` for the CLI fixture, it returned the matching reply with `"backfill":true` and exited 0 in 0.70 s. |
| Restore Wi-Fi after Juan sends a message from his phone | Pending a manual run with Juan. The watch should replay the message with `"backfill":true` and emit no gap line. Unit tests cover recovery from reconnect and overflow gaps. |
| Append lines with `--exec 'cat >> x.jsonl'` | The handler appended the three original JSON lines in order. The CLI wrote no additional stdout and exited 0 in 0.37 s. |
| Continue after a handler exits 1 | The CLI printed `slack-remote: --exec exited 1 for ts 1796274251.854519` and ran the handlers for both remaining events. The watch exited 0 in 0.42 s. |
| Interrupt a running handler | SIGINT reached the shell and its foreground `sleep` process. The CLI returned the `interrupted` envelope and exited 130 in under 0.01 s. |
| Quit and restart SlackRemote.app during an inbox watch | Quitting the helper returned `helper_unavailable` and exit 10 in 0.01 s. A message was posted from Slack desktop while the helper was down. The next watch auto-launched the helper, replayed the message once with `"backfill":true`, saved its timestamp, and exited 0 in 1.05 s. |

`swift build` passed. `swift test` passed 93 tests, including replay ordering, deduplication, the cap and gap line, thread filtering, per-conversation checkpoints, and handler input and environment.
