# Mobile State Screen

## Status

Approved on 2026-09-03 as the first slice of the iOS client, taken before the iCloud container so it can be verified on a simulator without app signing.

## Goal

Read the document `export-state` writes and render it correctly, including every way it can fail to be current.

The numbers are the easy half. The half that decides whether the app is trustworthy is telling the operator when what he is looking at is not true any more, because a file-reading client cannot tell a quiet Mac from a broken one by looking at the numbers.

## Source

`QuotaStateSource` resolves a path and reads the file at it.

Until the iCloud container exists, the path is `quota-state.json` in the app's documents directory, which a simulator run can be given a real document through.
Swapping to the container replaces the path resolution and nothing else, which is the reason the source is an interface rather than a call inside the screen.

## What the client must not re-derive

The export already settled these, and the client repeating any of them would be a second implementation that can disagree with the first:

- Whether a reset time is a real deadline. `boundary` says so. A `sliding` window must not be given a countdown, because its reset time advances with the clock and a countdown drawn from it never reaches zero.
- Whether the current pace runs out before the window turns over. `projection` says so.
- The used percentage, already rounded.

The client computes exactly one thing the document cannot carry: how old the document is, which depends on when it is read.

## States

The screen distinguishes six outcomes, and the last two are per provider rather than for the whole document:

| State           | Cause                                                         | What it says                                                    |
| --------------- | ------------------------------------------------------------- | --------------------------------------------------------------- |
| Absent          | No file at the path                                           | Nothing exported yet                                            |
| Unreadable      | Missing or malformed JSON, or a contract violation            | The document could not be read                                  |
| Unsupported     | `schemaVersion` the app does not know                         | The app is too old for this document, naming both versions      |
| Stale           | `generatedAt` older than two capture intervals, so 10 minutes | The Mac stopped reporting, with the age                         |
| Current         | Everything else                                               | The windows                                                     |
| Capture failing | A provider whose `capture.status` is not `complete`           | That provider's own numbers are behind, with the error category |

Unsupported is a refusal rather than a best effort. A client that renders an unknown version guesses at quota state, and a confident wrong number is worse than an admitted gap.

Stale and capture-failing are different failures and must not collapse into one message: the first means nothing is running, the second means the Mac is awake and one provider's capture is not working.

## Rendering rules

Each window shows its key, its used percentage, and a bar.

A `fixed` window shows its reset time and the time remaining.
A `sliding` window shows neither, and says its reset time is not a deadline.
An `unknown` window shows the reset time without a countdown.

A projection with a non-null `exhaustedAt` is the headline for that window, because running out before the window turns over is the only thing worth acting on.
A projection with a non-null `usedPercentAtReset` and no `exhaustedAt` shows the expected value at reset.
A withheld projection says why: a sliding boundary has no deadline, and a low `sampleCount` is not enough history yet, with the count shown so a weak reading reads as weak.

## Non-goals

The iCloud container and app signing, the widget target and its App Group, notifications, history or charts, pull-to-refresh against the Mac, and any network call.

## Acceptance criteria

1. A test proves a valid document parses into its providers and windows.
2. A test proves an unknown `schemaVersion` is refused rather than rendered.
3. A test proves malformed JSON and a missing required field are both reported as unreadable.
4. A test proves a document older than the staleness threshold is stale and a fresh one is not.
5. A test proves a sliding window renders no countdown.
6. A test proves a window whose projection names an exhaustion time renders it as the headline.
7. A test proves a withheld projection states its reason and its sample count.
8. A test proves a provider whose capture failed is reported separately from staleness.
9. A test proves an absent file renders the absent state rather than an error.
