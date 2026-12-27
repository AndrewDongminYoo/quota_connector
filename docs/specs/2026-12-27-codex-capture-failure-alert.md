# Codex Capture Failure Alert

## Status

Approved on 2026-12-27 for issues #47 and #48, including the threshold.

## Goal

Tell the user once when Codex capture keeps failing.
`docs/notes/2026-09-04-codex-usage-endpoint-outage.md` records the gap: capture failed for half an hour and nothing reported it.
The stored history of one installation from 2026-09-03 to 2026-12-27 holds 8 runs of 6 or more failures, and the longest has 45 attempts.

## Command

```plaintext
quota_connector notify-capture-failures --json [--database <absolute-path>] [--dry-run]
```

The flags, the default database and the error output match `notify-quota-reissues`.
Delivery uses the same QuotaBar app and the same `QUOTA_BAR_APP` override.
The command installs no schedule.

## Failure run

A failure run is the set of `failed` Codex attempts in `account_quota_capture_attempts` that are later than the latest attempt with another status.
If no other status exists, the run starts at the first attempt.

- `complete` and `degraded` attempts of any account end the run. Failed attempts have no account, so all attempts form one series.
- A successful attempt with the same timestamp as a failed attempt ends the run.
- The time of the first failed attempt identifies the run.
- The threshold is 6 attempts, which is about 30 minutes at the five-minute cadence. It is not configurable.

The command looks only at the current run.
It never announces a run that ended before the command looked, and it needs no backfill on the first use.
A run that is still current on the first use is announced.

## Claim and delivery

```sql
CREATE TABLE codex_capture_failure_notifications (
  run_started_at_ms INTEGER PRIMARY KEY,
  notified_at_ms INTEGER NOT NULL,
  delivered INTEGER NOT NULL CHECK (delivered IN (0, 1))
);
```

1. Read the current run. Stop if it is below the threshold or already claimed.
2. Check that the app can deliver. If it cannot, report `notification_unavailable` and write nothing, so that the next schedule can still alert.
3. In one write transaction, read the run again, create the table if it is missing, and insert the claim. The availability check can take seconds, so a capture can end the run before this step.
4. Deliver after the commit, only if this process inserted the claim. Then set `delivered`.

No transaction is open during the availability check or the delivery, because a capture waits only 100 ms for the write lock.
The primary key makes overlapping command runs deliver at most one alert.
A failed delivery keeps its claim, is reported and is not retried.

## Output

| Case                 | Exit code | JSON                                                            |
| -------------------- | --------: | --------------------------------------------------------------- |
| Normal run           |         0 | `accepted`, `failedAttempts`, `recorded`, `delivered`, `failed` |
| `--dry-run`          |         0 | `accepted`, `dryRun`, `failedAttempts`, `alertPending`          |
| Delivery unavailable |         1 | `"error": "notification_unavailable"`                           |
| Database failure     |         1 | `"error": "notification_failed"`, also for a missing database   |
| Invalid arguments    |        64 | `"error": "invalid_input"`                                      |

`failedAttempts` is the length of the current run.
A database without the attempts table has no current run, so the count is 0.
`--dry-run` opens the database read-only, and it does not check whether the app is available.

## Alert text and privacy

The text is Korean.
It names Codex, the number of consecutive failed attempts and the latest failure cause.
The count is used instead of a duration, because a sleeping Mac makes the elapsed time misleading.

Each known error category maps to a fixed phrase.
An unknown category gets a generic phrase and never appears verbatim.
The alert and the JSON output contain no path, account key, session key, raw category or process text.

## Non-goals

- Recovery alerts, repeated reminders, a configurable threshold and retry after a failed delivery.
- Remote delivery, provider outage alerts and status-feed failures.
- Detection of a capture job that no longer runs.
- Claude and Antigravity captures.
- Automatic installation of a schedule.

## Verification

Behavioral tests with a fake delivery cover the threshold, the end of a run, the first use, unavailable and failed delivery, overlapping command runs, the preview and the alert text.
They also cover the existing readers on a database with the new table, and that local failures create no provider outage transition.
