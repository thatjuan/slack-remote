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

`swift build` passed. `swift test` passed 80 tests, including event decoding, filtering, JSON layout, overflow, reconnects, and streaming helper frames.
