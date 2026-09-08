# Quota Re-Issue Detection Calibration

## Scope

This note records the measurements that the `inspect-resets` rule was calibrated against.
`README.md` owns the rule and the command contract; this file holds only the evidence for them.
It reports counts and window arithmetic, and excludes account data, session data, and working paths.

## Sample base

Measured against the live connector database at 2026-08-31 06:37 UTC.

- 1912 Codex window observations across 4 bucket-and-slot series, from 2026-08-28 00:32 UTC.
- 40 Claude observations carrying quota, from 2026-08-31 02:50 UTC, each with up to two windows.

## Every simpler signal fails

| Candidate signal                            | Events reported | Unexpected re-issues among them |
| ------------------------------------------- | --------------: | ------------------------------: |
| The reset timestamp changed                 |            1504 |                               2 |
| The used percentage fell                    |               9 |                               2 |
| Both, with the shift exceeding elapsed time |               5 |                               2 |
| The same, restricted to `early`             |               2 |                               2 |

No noise floor rescues the reset-timestamp signal, because every Codex series advances its boundary with the clock: the change is real rather than jitter, and it recurs on every capture.
The usage signal fails from the other direction, because Claude windows trail the recent past and shed older usage while the boundary stays fixed.

## The prediction layer

The conjunction still reports re-issues that are not worth acting on: a window that rolled over exactly when it said it would, and a comparison anchored to an observation so old that its advertised boundary had already passed.
Both are separated by measuring each re-issue against the boundary the previous observation advertised, which the command reports as `predictedResetAt`.
A recovery before that boundary is the provider diverging from its own prediction and is marked `early`; one at or after it is a scheduled rollover.
Of the 5 re-issues in the table above, the 2 marked `early` are the Codex cases below, and the other 3 are one Claude window that reset on time plus two comparisons anchored to the 2026-08-27 fixture rows.

## The two unexpected re-issues

| Observed             | Used before | Used after | Unexplained boundary shift | Declared window |
| -------------------- | ----------: | ---------: | -------------------------: | --------------: |
| 2026-08-29 21:25 UTC |         45% |         0% |                   2773 min |       10080 min |
| 2026-08-31 02:32 UTC |         25% |         0% |                   1611 min |       10080 min |

Both arrived well before the boundary each had been advertising, so a rule keyed on the declared window length would have missed them.
The shift is the reset-timestamp delta minus the elapsed observation time, which is why a boundary that merely slides with the clock contributes nothing.

## Method note

Three separate defects in this rule were found by running it against the live database, and none of them by its unit tests.

The first implementation used the usage-drop signal alone and reported four Claude events that had not happened.
The second ended the observation series whenever a payload carried no percentage, which silently discarded a real five-hour reset at 2026-08-31 05:46 UTC, because Claude omits a window from the payload at the moment that window resets.
The third reported scheduled rollovers and stale comparisons alongside genuine early re-issues, which the prediction layer above now separates.

Every one of them passed a green suite first.
Fixture-backed tests could not have found them, because the fixtures encoded the same assumptions the rule did.
