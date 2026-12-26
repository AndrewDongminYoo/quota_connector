# Claude Usage Backup Capture

## Status

Approved on 2026-12-26.

## Goal

Claude quota is stored only while an interactive session renders its status line.
Without a session, or after a login switch that leaves old sessions bound to the previous login, the stored value becomes stale.
`capture-claude-usage` reads the quota of the current login at a low frequency and without a model request.

## Source

The command starts one Claude Code process:

```sh
claude -p '/usage' --output-format stream-json --verbose --no-session-persistence --safe-mode --strict-mcp-config --tools ''
```

On Claude Code 2.1.358 with a claude.ai login, this command returned in about 11 seconds with `num_turns` 0, `total_cost_usd` 0 and no session file.
Claude Code contacts Anthropic with its own authentication.
The connector sends no request and reads no OAuth credential or Keychain item.

The output is newline-delimited JSON.
A `system` message with subtype `init` carries `session_id`, one `assistant` message carries `usage_report`, and a `result` message ends the run.
A report must belong to the session that it is stored under.
Thus these are malformed output: a report before `init`, a second `init`, a message after `init` with a different `session_id`, and any message after `result`.
The [report type](https://code.claude.com/docs/en/agent-sdk/typescript#sdkusagereport) is documented as experimental, so its shape can change.

## Command

```sh
quota_connector capture-claude-usage --database <absolute path>
```

The database path is the only option, and the command does not read stdin.

1. Read `oauthAccount.accountUuid` and `oauthAccount.organizationUuid` from `.claude.json` in `CLAUDE_CONFIG_DIR`, or in `HOME` when that variable is unset or empty. The status-line adapter reads the same file and fields. A relative value of either variable is made absolute once, and the child process receives the absolute value, because it runs in another directory. If either value is missing or empty, fail with `claude_login_missing` before the database is opened.
2. Derive the account key exactly as `ingest-claude-statusline` does.
3. If the latest stored quota observation of that account is less than 30 minutes old, report `skipped` and stop. Observations of other accounts do not count.
4. Read the clock, then start `claude` once with closed stdin and a 60-second timeout. The working directory is `/`, which is outside any project. It is not the system temporary directory, because `TMPDIR` can be inside a project. It is not a new directory for each run, because Claude Code can record each working directory in its configuration.
5. On timeout, or when standard output exceeds 1 MiB, send SIGTERM, wait two seconds, and send SIGKILL if the child is still running.
6. Read the login again. If it changed or is missing, store nothing and fail with `claude_login_changed`.
7. Save the normalized windows through `SqliteQuotaSnapshotStore.saveStatuslineObservation` with the session ID of the run. The session binding, the weekly reset check and the 5-minute interval apply as they do to a status-line observation. A rejected observation is reported as `skipped`.
8. Record the run. A stored or skipped observation and its record are one transaction, so neither is kept without the other.

There is no retry inside a run, because the next scheduled run is the retry.

The observation time is the start of the run.
A time after the run would make the next 30-minute run find an observation that is slightly too recent.

The child process receives only these variables, when they are set:

- `HOME`, `USER`, `PATH` and `CLAUDE_CONFIG_DIR`, which it needs to start and to find the login
- `HTTPS_PROXY`, `HTTP_PROXY` and `NO_PROXY`, in upper and lower case
- `NODE_EXTRA_CA_CERTS` and `CLAUDE_CODE_CERT_STORE`

All other variables of the caller are withheld.
Some select an identity or endpoint other than the login in `.claude.json`, such as `ANTHROPIC_API_KEY` and `CLAUDE_CODE_OAUTH_TOKEN`, and the quota would then be stored under the wrong account.
Others contain credentials or the project path of the caller, such as `PWD` and `CLAUDE_PROJECT_DIR`.
Client certificates for mutual TLS are not supported, because they need a key passphrase in the environment.

## Normalization

`session` is the 5-hour window and `weekly_all` is the 7-day window.
Other row kinds and extra fields are ignored without validation.
A report with one of the two windows stores that window.

`percent` must be a finite number from 0 to 100.
`resets_at` must be null or an ISO-8601 timestamp with seconds and an offset.
A date, time or offset that is out of range is invalid.
It is rounded to the nearest whole second, because the status line reports whole epoch seconds and the weekly reset check compares exact times.

A window with a null `resets_at` is validated but not stored, as if the report omitted it.
The status line also omits a window that has no reset.
A stored percentage without a reset time would hide the next re-issue from `inspect-resets` and `notify-quota-reissues`, because they compare the reset times of consecutive percentages.

## Storage

Quota goes to the existing `quota_snapshots` table.
Each started run, and each attempt to start a missing executable, adds one row to a new table that only this command creates:

```sql
CREATE TABLE IF NOT EXISTS claude_usage_capture_attempts (
  id INTEGER PRIMARY KEY,
  observed_at_ms INTEGER NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('stored', 'skipped', 'failed')),
  error_category TEXT,
  CHECK ((status = 'failed') = (error_category IS NOT NULL))
);
```

No reader uses this table, and the exported document does not change.

| Category                          | Cause                                                                                                                                  |
| --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `claude_not_found`                | The executable is missing                                                                                                              |
| `claude_start_failed`             | The executable exists but cannot start                                                                                                 |
| `claude_timed_out`                | The run did not finish in 60 seconds                                                                                                   |
| `claude_failed`                   | A non-zero exit code                                                                                                                   |
| `claude_output_malformed`         | Output above 1 MiB, a line that is not a JSON object, no `init` session ID, no `result` message, or a break of the session rules above |
| `claude_login_changed`            | The login after the run differs from the login before it                                                                               |
| `claude_usage_report_missing`     | No `usage_report`, as in older versions                                                                                                |
| `claude_usage_limits_unavailable` | `rate_limits` is null, or `limits` is null or empty                                                                                    |
| `claude_usage_windows_missing`    | Neither `session` nor `weekly_all` is present with a reset time                                                                        |
| `claude_usage_contract_invalid`   | A wrong type, an invalid percentage or reset time, or a duplicate window or report                                                     |
| `persistence_failed`              | SQLite rejected the observation or its run record                                                                                      |

`claude_login_missing` is returned but not recorded, because no run starts.
A setup that uses only an API key fails this way.

## Output

| Outcome | Exit code | Output                                                 |
| ------- | --------: | ------------------------------------------------------ |
| Stored  |         0 | `{"accepted":true,"provider":"claude"}`                |
| Skipped |         0 | `{"accepted":true,"provider":"claude","skipped":true}` |
| Failed  |         1 | `{"accepted":false,"error":"<category>"}`              |
| Usage   |        64 | `{"accepted":false,"error":"invalid_input"}`           |

The database, output and errors contain no raw session ID, account UUID, email, path, raw output or credential.

## Non-goals

- Direct requests to a usage endpoint, and any read of OAuth credentials or the Keychain.
- Backup capture for Codex or Antigravity.
- Model-scoped limits, usage credits and session cost.
- Changes to the exported document, the notifier, the status-line adapter, QuotaBar or the mobile app.
- Automatic installation or change of a scheduled job.
