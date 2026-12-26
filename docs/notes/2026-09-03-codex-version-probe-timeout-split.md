# Codex Version-Probe Timeout Split

## Scope

This note records why `codex_version_failed` was split into two categories on 2026-09-03, the stored baseline before the split, and what the follow-up observation must answer.
It intentionally excludes quota percentages, reset timestamps, session data, and working paths.

## Problem

`codex_version_failed` covered three different outcomes of the `codex --version` probe: the 5-second timeout, a non-zero exit, and an unparsable version line.
The stored rows could not tell them apart, so the dominant failure category on this machine had no diagnosable cause.

The failures cluster in time rather than spreading evenly.
Every cluster between 2026-08-30 and 2026-09-03 overlapped a work session in another project that spawns several `codex app-server` processes in parallel from a pinned release binary, and the load average at inspection time was above the core count.
The clusters on 2026-09-01 overlap no recorded work in either repository, so the load explanation is a hypothesis, not a measurement.

The pinned binary itself is ruled out as a cause: the scheduled job resolves `codex` through `PATH` to the standalone `current` symlink, the pin points at a separate release directory, and the stored `source_version` sequence advances monotonically with no reversion.

## Change

The `TimeoutException` branch of the version probe now reports `codex_version_timed_out`.
A non-zero exit, an unparsable version line, and a start failure other than a missing executable stay `codex_version_failed`.
No other category changed, and no stored row was rewritten.

The category lists in `docs/specs/2026-08-27-codex-rate-limit-contract-spike.md` and `docs/plans/2026-08-27-codex-rate-limit-contract-spike.md` carry the new name.

## Baseline before the split

All capture-attempt rows stored before the new bundle was installed, read on 2026-09-03 at 12:07 KST:

| Status   | Category                             | Rows |
| -------- | ------------------------------------ | ---- |
| complete |                                      | 1210 |
| failed   | `codex_version_failed`               | 55   |
| failed   | `app_server_initialize_failed`       | 12   |
| failed   | `app_server_rate_limits_read_failed` | 1    |

Rows from before the split keep the undivided `codex_version_failed` name, so a comparison must start at the installation time below.

## Verification

- `dart analyze`, `dart format --output=none --set-exit-if-changed`, and `dart test -j 1` passed in `apps/connector`; cspell passed over the changed files.
- The freshly built bundle was run against a scratch database with a fake `codex` that sleeps past the timeout, a fake that exits 1, and the real executable, in that order.
  The rows read `codex_version_timed_out`, `codex_version_failed`, and `complete` with the installed version.
- The bundle was installed at 12:10 KST and the launchd job was booted out and bootstrapped again, following the code-signing requirement recorded in project memory.

## Follow-up observation

Read the split after several days of scheduled captures:

```sh
sqlite3 "$HOME/.local/state/quota_connector/quota.sqlite3" \
  "select date(observed_at_ms/1000,'unixepoch','+9 hours') as day_kst, error_category, count(*)
   from account_quota_capture_attempts
   where status <> 'complete' and observed_at_ms > strftime('%s','2026-09-03 03:10:00')*1000
   group by day_kst, error_category order by day_kst;"
```

If nearly every former `codex_version_failed` row now reads `codex_version_timed_out` and still clusters with heavy local sessions, the load hypothesis holds and the remedy is a longer probe budget or a retry, not a Codex fix.
If a meaningful share stays `codex_version_failed`, the probe is seeing a non-zero exit or an unexpected version line, and the next step is to capture the exit code and output shape without storing raw process text.

## Result on 2026-12-26

The stored attempts from 2026-09-03 03:10 UTC to 2026-12-26 contain these totals for the version-probe categories and for complete captures.
Other failure categories are not listed.

| Status   | Category                  | Rows  |
| -------- | ------------------------- | ----- |
| complete |                           | 29131 |
| failed   | `codex_version_timed_out` | 147   |
| failed   | `codex_version_failed`    | 2     |

Nearly every version-probe failure is a timeout, so the split selects a longer probe budget or a retry.

The decision is one retry.
The connector runs `codex --version` a second time only when the first probe times out and its child process has exited.
Each probe keeps the 5-second limit, and a second timeout reports `codex_version_timed_out`.
One capture still writes one attempt row, so a `codex_version_timed_out` row written by a bundle with this change normally represents two timed-out probes.
It represents one probe only when the exit of the first child process is not confirmed after the forced stop.

Most failure runs are one attempt long at the capture cadence, which suggests that a second probe is likely to succeed.
That is an inference: the success rate of an immediate retry was not measured.
The load explanation is also still not measured, because these totals do not compare the failures with the machine load.
