# Quota Re-Issue Notifier Verification

## Scope

This note records how the notifier specified in `docs/specs/2026-09-03-quota-reissue-notifier.md` was verified on 2026-09-03.
It excludes quota percentages, reset timestamps, session data, and working paths.

## Delivery reaches Notification Center from a LaunchAgent

The load-bearing unknown was whether a scheduled job can deliver at all, because the job runs in the GUI domain with `PATH` reduced to `/usr/bin:/bin:/usr/sbin:/sbin`.

A throwaway LaunchAgent carrying exactly that `PATH` ran `osascript` once and exited 0, and the macOS notification database recorded a matching entry at 13:01:38 KST.
The agent was booted out afterwards and the scheduled Codex capture job was confirmed unaffected.

## The exit code is not the delivery

`osascript` exits 0 whether or not anything appears, so the exit code alone would have been a vacuous pass.
Two further facts came out of reading the notification database rather than trusting that code:

- The `presented` column is `0` for all 32 records the database held, including notifications from Chrome, Codex, and Warp. It does not report whether a banner appeared, so nothing available here proves a notification reached the operator's eyes.
- The database write is asynchronous. A check two seconds after a delivery found nothing and looked like a failure; the same query found both records shortly afterwards. A delivery check that reads immediately will report a false negative.

The Work focus mode was active throughout, which suppresses banners and which the notifier cannot detect.

## Behavior against real stored data

A copy of the live database was used so the operator's own state stayed untouched, which was confirmed by listing its tables afterwards.

| Run                                | Result                                       |
| ---------------------------------- | -------------------------------------------- |
| First run against existing history | `backfilled: true`, 16 recorded, 0 delivered |
| Second run with nothing new        | 0 recorded, 0 delivered                      |
| Two rows released, third run       | 2 recorded, 2 delivered                      |

The 16 backfilled rows were 13 Claude five-hour, 1 Claude seven-day, and 2 Codex primary re-issues, which matches the counts `inspect-resets` reports for the same database.
The two released rows produced two notification records at 13:13:16 KST, which is the full path from stored observation to Notification Center through the built CLI bundle.

## The tests discriminate

The suite went red before the implementation existed, but a compile error is weak evidence that the assertions check anything.
Replacing `INSERT OR IGNORE` with `INSERT OR REPLACE` in the claim statement, which defeats deduplication while leaving everything else intact, failed four of the nine tests.
The original statement was restored and the suite passed again.

## Two defects that the first round of gates missed

A review pass after the implementation was green found both, and neither could have been caught by the suite as written.

**A percentage reached the notification text unrounded.** The live database stores `56.00000000000001` for one real Claude five-hour re-issue, and the first renderer dropped a trailing zero without rounding, so that banner would have read `56.00000000000001%`. Every fixture used values that format cleanly, and the only real deliveries exercised were two Codex rows at 45 and 0, so nothing in the run touched the failing shape. The renderer now rounds to one decimal place, and the exact stored value is a test case.

**The first-run test keyed on the table existing rather than on the backfill having finished.** Creating the table and filling it were two statements, so a run that died between them left the table present and empty and the next run would have announced the whole history. Making the predicate "the table holds no rows" fixes that and introduces a worse bug, caught by an existing test: a first run that finds no re-issues also leaves the table empty, so the first real re-issue would be swallowed. The two statements now share one transaction, which makes the table's existence a sound record and leaves both behaviors correct.

## Gates

`dart analyze` and `dart test -j 1` passed for `apps/connector` at 69 tests, `dart analyze` and `dart test` passed for `packages/quota_core`, and cspell passed over all 56 tracked files, which is how CI runs it. The first round had checked only the changed Markdown, so the new Dart files were never scanned.

`dart format --output=none --set-exit-if-changed` initially reported a change and was misread as passing, because `$?` after a pipe is the exit code of `tail` rather than of the formatter.
Re-running it without a pipe returned 1, the formatter was applied, and the re-check returned 0.

## Deployed

The operator asked for the notifications, so the schedule was installed on 2026-09-03 at 13:33 KST.

The installed CLI bundle was replaced with the build carrying the notifier, and the existing Codex capture job was booted out and bootstrapped again, because launchd caches a code requirement for the program it runs.
That job came back at `last exit code = 0` and wrote a fresh `complete` capture at 13:33:25 KST.

A second LaunchAgent now runs `notify-quota-reissues` every 300 seconds, matching the capture cadence.
Its plist mirrors the shape the delivery probe verified rather than the capture job's, so it declares neither `ProcessType` nor `LowPriorityIO`, and it writes no stderr file, which keeps the retention bound the launchd non-goal in the 2026-08-26 spec asked for.

The first scheduled run backfilled 16 rows and delivered nothing, which is the burst guard working on real data:

| Provider | Window          | Rows |
| -------- | --------------- | ---: |
| Claude   | `fiveHour`      |   13 |
| Claude   | `sevenDay`      |    1 |
| Codex    | `codex:primary` |    2 |

A second run recorded nothing further, and the installed binary was separately proven to deliver by releasing two rows on a scratch copy: two notification records appeared at 13:34:37 KST while the live table stayed at 16 rows and zero deliveries.

Both jobs report `last exit code = 0`.
The previous bundle is kept in this session's scratch directory in case a rollback is wanted.
