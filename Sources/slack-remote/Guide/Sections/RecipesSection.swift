extension Guide {
    static let recipesSection = GuideSection(id: "recipes", title: "Common tasks", body: #"""
    ### Post to your self-DM and read it back

    ```sh
    team=T0123ABCD
    identity=$(slack-remote whoami --team "$team") && dm=$(printf '%s\n' "$identity" | jq -er '.result.selfDM') &&
      post=$(slack-remote send --team "$team" --channel "$dm" --text 'hello from the guide') &&
      ts=$(printf '%s\n' "$post" | jq -er .result.ts) &&
      read_result=$(slack-remote read --team "$team" --channel "$dm") &&
      printf '%s\n' "$read_result" | jq -er --arg ts "$ts" '.result.messages[] | select(.ts==$ts) | .text'
    ```

    ### Summarise today's messages in a channel

    ```sh
    since="$(date -v0H -v0M -v0S +%s).000000"
    read_result=$(slack-remote read --dest ops --since "$since" --limit 2000) &&
      printf '%s\n' "$read_result" | jq -r '.result | .stopReason, (.messages[] | [.ts, .user, .text] | @tsv)'
    ```

    Summarise the returned messages. Check `stopReason` before treating them as a full day's history. The macOS `date` command uses local midnight here.

    ### Ask in a thread and wait up to an hour for one person

    ```sh
    parent=1700000000.000100
    reply=$(slack-remote reply --dest ops --thread "$parent" --text 'Is the build ready for review?') &&
      ts=$(printf '%s\n' "$reply" | jq -er .result.ts) &&
      slack-remote watch --dest ops --thread "$parent" --since "$ts" --from U0123ABCD --count 1 --for 3600
    ```

    ### Find your messages about deploy from last week

    ```sh
    days=$(( $(date +%u) - 1 ))
    end=$(date -v-"$days"d +%F)
    start=$(date -v-"$((days + 7))"d +%F)
    matches=$(slack-remote search --team T0123ABCD --query "deploy after:$start before:$end" --from-me --sort timestamp) &&
      printf '%s\n' "$matches" | jq -r '.result.results[] | [.text, .permalink] | @tsv'
    ```

    ### Upload a file to a thread

    ```sh
    parent=1700000000.000100
    upload=$(slack-remote upload --dest ops --thread "$parent" --file ./report.pdf --timeout 60) &&
      printf '%s\n' "$upload" | jq -r '.result.fileId'
    ```

    ### Download attachments from recent messages

    ```sh
    mkdir -p attachments &&
    slack-remote read --dest ops --limit 20 |
      jq -r '.result.messages[].files[].id' |
      while read -r id; do
        slack-remote download --team "$TEAM_ID" --file "$id" --out "./attachments/$id"
      done
    ```

    Name output files by ID: `name` comes from Slack and the CLI does not sanitize `--out`, so using it as a path is the caller's risk.

    ### React with ✅ when the task is done

    ```sh
    ts=1700000000.000100
    reaction=$(slack-remote react --dest ops --ts "$ts" --emoji white_check_mark) &&
      printf '%s\n' "$reaction" | jq -e '.result.reacted'
    ```
    """#)
}
