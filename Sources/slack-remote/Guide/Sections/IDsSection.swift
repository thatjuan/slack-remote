extension Guide {
    static let idsSection = GuideSection(id: "ids", title: "Identifiers", body: #"""
    ```sh
    date +%s.000000
    slack-remote read --team T0123ABCD --channel C0123ABCD --thread 1700000000.000100
    ```

    | ID | Format and use |
    | --- | --- |
    | Team | `T0123ABCD` (the CLI also accepts an `E` prefix). Use it to select a workspace. |
    | Conversation | `C0123ABCD` for a channel, `G0123ABCD` for a private or group conversation, or `D0123ABCD` for a DM. |
    | User | `U0123ABCD` or `W0123ABCD`. |
    | Bot | `B0123ABCD`. |
    | Message | `ts`, a string with ten digits, a dot, and six digits, such as `1700000000.000100`. |
    | Account | The UUID returned by `accounts list`. |
    | Destination name | 1–32 characters from `[a-z0-9_-]`. |

    Keep `ts` as a string. Converting it to a number can lose precision or trailing zeros. In a reply, `threadTs` points to the parent `ts`. For `--thread`, pass the parent's timestamp. `--since` and `--until` exclude the given timestamp. Use `date +%s.000000` for a current timestamp at whole-second precision.

    For commands that target one conversation, use `--dest NAME` or both `--team` and `--channel`. A `--channel` value can be any of the conversation IDs above. See `search` and `watch` for their selector rules.
    """#)
}
