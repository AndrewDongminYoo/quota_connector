# Quota Re-Issue Detection Calibration

## Scope

This note records the measurements that the `inspect-resets` rule was calibrated against.
`README.md` owns the rule and the command contract; this file holds only the evidence for them.
It reports counts and window arithmetic, and excludes account data, session data, and working paths.

## Sample base

Measured against the live connector database at 2026-08-31 05:14 UTC.

- 1872 Codex window observations across 4 bucket-and-slot series, from 2026-08-28 00:32 UTC.
- 25 Claude observations carrying quota, from 2026-08-31 02:50 UTC, each with up to two windows.

## Both single signals fail

| Candidate signal | Events reported | Genuine re-issues among them |
| --- | ---: | ---: |
| The reset timestamp changed | 1473 | 2 |
| The reset timestamp changed by more than a minute | 1425 | 2 |
| The used percentage fell | 8 | 2 |
| Both, with the shift exceeding elapsed time | 2 | 2 |

Raising a noise floor does not rescue the reset-timestamp signal: every Codex series advances its boundary with the clock, so the change is real rather than jitter.
The usage signal fails from the other direction, because Claude windows trail the recent past and shed older usage while the boundary stays fixed.

## The two genuine re-issues

| Observed | Used before | Used after | Unexplained boundary shift | Declared window |
| --- | ---: | ---: | ---: | ---: |
| 2026-08-29 21:25 UTC | 45% | 0% | 2773 min | 10080 min |
| 2026-08-31 02:32 UTC | 25% | 0% | 1611 min | 10080 min |

Both arrived well before the boundary each had been advertising, so a rule keyed on the declared window length would have missed them.
The shift is the reset-timestamp delta minus the elapsed observation time, which is why a boundary that merely slides with the clock contributes nothing.

## Method note

The first implementation used the usage-drop signal alone, passed its unit tests, and then reported four Claude events that had not happened.
The false positives appeared only when the command was run against the live database.
Fixture-backed tests could not have found them, because the fixtures encoded the same assumption the rule did.
