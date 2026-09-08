# Client State Export Verification

## Scope

This note records how the export specified in `docs/specs/2026-09-03-client-state-export.md` was verified on 2026-09-03.
It excludes session data and working paths, and it quotes the quota figures that the export itself is designed to publish.

## What the document says about real usage

Run against the live database at 14:34 KST with the built bundle, the document came to 1,219 bytes and held five windows:

| Provider | Window                   | Used | Boundary | At reset | Runs out             |
| -------- | ------------------------ | ---: | -------- | -------: | -------------------- |
| Claude   | `fiveHour`               |  54% | fixed    |    84.1% | no                   |
| Claude   | `sevenDay`               |  56% | fixed    |     100% | 2026-09-04 13:50 KST |
| Codex    | `codex:primary`          |  71% | fixed    |     100% | 2026-09-04 12:48 KST |
| Codex    | second bucket, primary   |   0% | sliding  | withheld | withheld             |
| Codex    | second bucket, secondary |   0% | sliding  | withheld | withheld             |

Two of those are real warnings that no existing command surfaced: at the pace of the last 24 hours, both the Claude seven-day window and the main Codex bucket reach their limit roughly a day from now, and the Codex one does so four days before its window turns over.
Both sliding windows were classified correctly and carry withheld projections with their true sample counts, which is the case the whole classification exists for.

## Boundary classification rests on measurement

Over the 24 hours to 2026-09-03, transitions between consecutive observations divided cleanly:

| Series                         | Transitions | Held | Moved with the clock |
| ------------------------------ | ----------: | ---: | -------------------: |
| `codex/primary`                |         277 |  273 |                    0 |
| Second Codex bucket, primary   |         277 |    0 |                  277 |
| Second Codex bucket, secondary |         277 |    0 |                  277 |
| Claude five-hour               |         122 |  118 |                    0 |

A sliding series never holds even once, which is why one held transition is enough to decide `fixed` and why an absence of slides is the wrong test.
The four non-holds on `codex/primary` are the genuine re-issues `inspect-resets` already reports; they read as jumps rather than as slides, so they do not disturb the verdict.

## The tests discriminate

Replacing the rule with the naive form, which requires every transition in the lookback to have held, failed the re-issue case and nothing else.
That is the intended discrimination: the naive rule is wrong precisely when a real re-issue sits inside the lookback.
The original rule was restored and the suite passed again.

## A fixture that would have flaked in CI

The first version of the re-issue fixture called the timestamp helper inside its insert loop, so each row received a boundary a few milliseconds from its neighbour's.
No transition then held, the classification came out `unknown`, and the test's verdict depended on whether consecutive clock reads landed in the same millisecond.
It passed once and failed on the next identical run, which is how it was noticed rather than shipped.
Boundaries are now computed once per group, and the suite was run five times in a row to confirm the flake was gone.

## Timestamp precision

`generatedAt` came out with a six-digit fraction because Dart renders microseconds, while every other timestamp in the document is built from a stored millisecond value.
A strict ISO-8601 parser on the client rejects that fraction, and the planned widget is Swift, so the field is now built from milliseconds like the rest and a test pins the format.
This was caught by reading the real document rather than by any gate.

## Gates

`dart analyze` and `dart test -j 1 --test-randomize-ordering-seed=random` passed for `apps/connector` at 84 tests, the same pair passed for `packages/quota_core` at 17, `dart format --set-exit-if-changed` passed over both packages, the passthrough syntax check and its Node suite passed, and cspell passed over all 57 tracked files.

## Not deployed

No schedule writes this document yet, and the installed bundle is unchanged.
Choosing the iCloud container path belongs with building the client, since the container identifier comes from the app.
