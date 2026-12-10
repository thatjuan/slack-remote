# download

Download a Slack file attachment to a local path.

```sh
slack-remote download --team T0123ABCD --file F012AB3CDE4 --out ./report.pdf
slack-remote download --team T0123ABCD --file F012AB3CDE4 --out ~/Downloads/report.pdf --force --max-size 200000000 --timeout 60
```

Pass `--file F` with a Slack file ID (`^F[A-Z0-9]{2,}$`), as found in `read` (`.result.messages[].files[].id`), `search --type files`, or an `upload` receipt (`fileId`). Supply `--team T` when several visible workspaces are signed in; with one visible workspace, `--team` is optional.

`--out PATH` is required. `~` is expanded and relative paths resolve against the current working directory. The parent directory must already exist and be writable. Without `--force`, an existing file or symlink at `PATH` fails with `file_rejected` (`exists`) before contacting Slack; with `--force`, an existing file or symlink is replaced atomically without following the symlink. An existing directory always fails with `file_rejected` (`is_directory`).

The default size limit is 50,000,000 bytes. Set `--max-size` from 1 to 1,000,000,000 bytes to change the limit. Use `--timeout S` to change the 15-second default. `download` is a read and has no `--dry-run`.

External files (such as Google Drive or Dropbox links), tombstones, `hidden_by_limit` files, and Slack canvases or posts (`quip`, `canvas`, `post`) are not downloadable and fail with `file_rejected` (`not_downloadable`). Files shared in a Blocked conversation fail with `policy_denied` (`conversation_blocked`).

```json
{
  "team": "T0123ABCD",
  "fileId": "F012AB3CDE4",
  "name": "report.pdf",
  "title": "Q3 report",
  "mimetype": "application/pdf",
  "size": 24576,
  "path": "/Users/me/project/report.pdf"
}
```

`path` is the absolute, tilde-expanded output path, and `size` is the number of bytes actually written.

Common errors: `file_not_found` (exit 13) when Slack cannot find the file; `file_rejected` (exit 15) with `reason` `invalid_id`, `exists`, `is_directory`, `unwritable`, `not_downloadable`, or `too_large`; `policy_denied` (exit 16) for a Locked workspace or a file shared in a Blocked conversation; `timeout` (exit 18); `session_unavailable` (exit 11).
