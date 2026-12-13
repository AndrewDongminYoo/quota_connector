# Client State Export

## Status

Approved on 2026-09-03, when the operator chose an iOS client fed through an iCloud container and a Flutter app with a small SwiftUI widget.

This is the Mac half only. The client is built separately and is not in scope here.

## The scope line this crosses

`README.md` says the milestone "does not start a background daemon, call provider or relay APIs, deliver anything off this machine, or include mobile UI", and `AGENTS.md` defers mobile UI until a separately approved task requires one.
Writing a state file into an iCloud container moves data off this machine, so that sentence stops being true and `README.md` has to say what does leave and what does not.

Nothing else about the privacy contract changes.
The installation secret stays a 32-byte blob in `connector_metadata` and remains the HMAC key for `session_key`; neither it nor any session key appears in the exported document.
A phone client therefore cannot read the stored rows and does not need to: it reads an aggregate the Mac has already interpreted.

## Goal

Produce one small, versioned document that a client can render without re-deriving anything.

The stored numbers mislead when read raw, which is why the interpretation belongs here rather than in the app.
Two providers behave differently, measured over the 24 hours to 2026-09-03:

| Series                         | Captures | Boundary held | Boundary moved with the clock |
| ------------------------------ | -------: | ------------: | ----------------------------: |
| `codex/primary`                |      277 |           273 |                             0 |
| Second Codex bucket, primary   |      277 |             0 |                           277 |
| Second Codex bucket, secondary |      277 |             0 |                           277 |
| Claude five-hour               |      122 |           118 |                             0 |

Both windows of the second Codex bucket advance `resets_at` on every single capture, so their reset time is not a deadline and a countdown drawn from it would never reach zero.
`codex/primary` and the Claude windows hold a real boundary, and the handful of changes are the genuine re-issues `inspect-resets` already reports.

## The document

One JSON object, written whole:

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-09-03T05:20:00.000Z",
  "providers": [
    {
      "provider": "claude",
      "observedAt": "2026-09-03T05:13:55.000Z",
      "capture": null,
      "windows": [
        {
          "key": "fiveHour",
          "usedPercent": 48,
          "resetsAt": "2026-09-03T07:20:00.000Z",
          "boundary": "fixed",
          "projection": {
            "usedPercentAtReset": 74.6,
            "exhaustedAt": null,
            "sampleCount": 12
          }
        }
      ]
    },
    {
      "provider": "codex",
      "observedAt": "2026-09-03T05:13:55.000Z",
      "capture": { "status": "complete", "error": null },
      "windows": [
        {
          "key": "codex:primary",
          "usedPercent": 70,
          "resetsAt": "2026-09-07T02:29:18.000Z",
          "boundary": "fixed",
          "projection": {
            "usedPercentAtReset": null,
            "exhaustedAt": null,
            "sampleCount": 2
          }
        }
      ]
    }
  ]
}
```

All providers use the same window shape.
The optional `antigravity` entry has `source` set to `agy` and no account key.
Only `gemini:fiveHour` (300 minutes) and `gemini:sevenDay` (10080 minutes) are available.
An absent bucket is omitted from the latest observation and never filled from older data.
An empty list means no current quota reading.
A missing reset stays null.

`schemaVersion` is the compatibility gate. A client that does not know a version must say so rather than guess, because the alternative is a confident wrong reading of quota state.

`capture` is null for a provider that records no capture attempts. Codex uses an attempt table, while Antigravity records errors alongside its observations.
Claude writes observations directly, so its freshness is `observedAt` alone.

`usedPercent` and `usedPercentAtReset` are rounded to one decimal place, and a trailing `.0` is dropped. A stored percentage is a SQLite real carrying float noise, and the live database holds `56.00000000000001`; the notifier already learned this the expensive way.

`projection` is always an object, never null, so the client branches on one field rather than two shapes. `sampleCount` is always an integer, and `usedPercentAtReset` and `exhaustedAt` are null when no projection could be computed.

## Boundary classification

`boundary` is `fixed`, `sliding`, or `unknown`, and it is decided from the transitions between consecutive observations of that series, not from the single latest one.

Classify each of the most recent 12 transitions:

- **held** when the reset time is unchanged.
- **slid** when the reset time advanced within 60 seconds of the elapsed time between the two observations.
- **jumped** otherwise, which is what a re-issue looks like.

Then:

- `fixed` when at least one transition held.
- `sliding` when none held and at least three slid.
- `unknown` otherwise, including a series with fewer than three transitions.

A single held transition is enough to decide `fixed` because a sliding series never holds: over 24 hours the second Codex bucket held on 0 of 277 transitions in both its windows.
Requiring a held transition rather than an absence of slides is what keeps a re-issue from misclassifying a fixed series, since the transition straight after a re-issue is a jump and the ones around it still hold.

A client must not draw a countdown for a `sliding` window.

## Projection

`projection` answers the only question worth opening the app for: whether the current pace runs out before the window turns over.

It is computed only for a `fixed` boundary, because a sliding one has no deadline to run out against; a `sliding` or `unknown` window carries the object with null values and its true `sampleCount`.
The rate comes from the observations since the current boundary was last established, within a 24-hour lookback.
The bound keeps the query small and makes the rate describe the recent pace: a seven-day window otherwise averages a burst away across days, and a five-hour window fits inside the bound anyway.
The same 24-hour lookback supplies the transitions that classify the boundary.
`usedPercentAtReset` is the last value extended at that rate to the reset time and capped at 100; `exhaustedAt` is when the extension reaches 100, and is null when it does not before the reset.

`usedPercentAtReset` is null when fewer than three observations back it, which is the normal state for the minutes right after a window turns over, and `sampleCount` always reports how many there were so the client can show a weak projection as weak rather than as fact.
A flat or falling rate yields the current value and a null `exhaustedAt` rather than a projection into the past.

Sampling supports this: over the six hours to 2026-09-03 the median gap between Claude observations was five minutes across 59 gaps, and 77 to 93 percent of daily rows carry the five-hour window.

## Staleness

A client reading a file cannot tell a quiet Mac from a broken one, and that failure is silent by construction: when the capture job dies, nothing is written and the last document simply stays.

`generatedAt` is therefore mandatory and the client renders its age.
For Codex, `capture` repeats the last capture status so a phone can distinguish "the Mac is asleep" from "the Mac is awake and Codex capture is failing".
Claude has no equivalent, so a stale `observedAt` is the only signal there, and the client reads a Claude window older than roughly two capture intervals as stale.

## Command

```sh
quota_connector export-state --json --database <absolute path> --output <absolute path>
```

`--output` is required and absolute, and the command hardcodes no iCloud container: the path belongs to the installation, exactly as `--database` already does.

The document replaces the file whole, written to a temporary file in the destination directory and renamed over the target.
Sharing the directory keeps the rename on one filesystem, which is what makes it atomic, so a reader sees either the previous document or the new one and never a partial one.
A run that fails before the rename leaves the existing document byte-identical, and the file cannot grow because each run replaces it.
That bound is deliberate. A log without a rotation bound, written by another usage tool on this machine, reached 134 MB and 1,439,890 lines by 2026-08-17 and caused 36 out-of-space failures; a five-minute writer earns its retention bound up front.

Standard output carries the usual acknowledgement, not the document.

## Non-goals

The Flutter app, the widget, the App Group, the iCloud container identifier, history or series export, notification state, retention of past documents, and any network call.

## Acceptance criteria

1. A test proves a window whose boundary moved with the clock on every capture is reported `sliding`, and one that held is reported `fixed`.
2. A test proves a series holding its boundary stays `fixed` across a re-issue that jumped it.
3. A test proves a `sliding` window carries null projection values and its true `sampleCount`.
4. A test proves a rising series projects a `usedPercentAtReset` above the current value, and an `exhaustedAt` inside the window when the rate reaches 100 before the reset.
5. A test proves fewer than three observations yields null projection values with the true `sampleCount`.
6. A test proves a flat or falling series yields the current value and a null `exhaustedAt`.
7. A test proves a stored percentage carrying float noise is rounded in the document.
8. A test proves the document carries no session key, no database path, and no filesystem path.
9. A test proves a run that cannot create its temporary file reports failure and leaves an existing document byte-identical.
10. A test proves a database holding one provider's tables alone exports that provider without failing.
11. `README.md` states what leaves this machine and what does not.
