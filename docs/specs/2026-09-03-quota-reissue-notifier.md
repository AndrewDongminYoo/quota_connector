# Quota Re-Issue Notifier

## Status

Approved on 2026-09-03 as the first delivery that surfaces stored state to the operator.

Both earlier spikes list alerts and notification threshold calculation as non-goals, and `AGENTS.md` defers them until a separately approved task requires them.
The operator's request to make product progress on 2026-09-03 is that approval, and it covers local delivery only.

## Goal

Tell the operator when a quota window came back, without opening the connector by hand.

The capture and detection halves already ship: `inspect-resets` computes every point where a provider replaced a quota window, and the shipped README calls that "the signal a future notifier would act on".
Nothing surfaces it, so the product is a logger rather than a connector.

## Scope

Add one CLI subcommand, `notify-quota-reissues`, that reads stored observations, delivers a local notification for each re-issue it has not delivered before, and records what it delivered.

It covers both providers, adds no network call, and installs nothing.
Scheduling is a README instruction, not an automatic edit, which keeps the standing prohibition on writing under `~/.claude` and `~/.codex` intact.

## Which re-issues fire

Every re-issue fires, and the notification text says whether it arrived early.

The README states that an `early` re-issue "is the subset a notifier should act on".
That claim is correct about anomalies and wrong as a notification trigger, measured against the live database on 2026-09-03 over roughly six days of captures:

| Provider | Re-issues | Early | On schedule |
| -------- | --------: | ----: | ----------: |
| Claude   |        14 |     0 |          14 |
| Codex    |         2 |     2 |           0 |

An early-only trigger would have delivered two notifications in six days and would never have fired for Claude, which is the provider the operator observes continuously through the status line.
The broader trigger delivers roughly two or three notifications a day, and `early` stays useful as a word in the message rather than as a filter.

Revisiting this decision means changing one predicate, so the cost of a redirect is a single line.

## Delivery

Deliver through `/usr/bin/osascript` with `display notification`.
That binary sits inside the restricted `PATH` a LaunchAgent already receives, so delivery adds no dependency and no PATH assumption.

Delivery was verified on 2026-09-03 from a throwaway LaunchAgent in the GUI domain with `PATH` set to `/usr/bin:/bin:/usr/sbin:/sbin`.
The agent exited 0 and the notification database recorded a matching entry at 13:01:38 KST.
Three limits came out of that probe and belong in the README rather than in code:

- The notification is attributed to Script Editor, because `osascript` has no bundle identifier of its own. Turning off Script Editor notifications silences this connector along with every other script on the machine.
- A Focus mode suppresses the banner. The Work focus was active during the probe, and the notifier cannot detect that.
- The `presented` column of the notification database is `0` for all 32 stored records, so it does not report whether a banner appeared. The record row proves delivery reached Notification Center and nothing proves it reached the operator's eyes.

A delivery failure is recorded and does not stop the remaining notifications.

## Storage

Add one table to the existing database, alongside the two independent stores already there:

```sql
CREATE TABLE quota_reissue_notifications (
  provider TEXT NOT NULL,
  window_key TEXT NOT NULL,
  observed_at_ms INTEGER NOT NULL,
  notified_at_ms INTEGER NOT NULL,
  delivered INTEGER NOT NULL CHECK (delivered IN (0, 1)),
  PRIMARY KEY (provider, window_key, observed_at_ms)
);
```

The primary key is the deduplication.
Each tick inserts with `INSERT OR IGNORE` and delivers only for rows the insert actually created, which removes the read-then-write race a five-minute schedule would otherwise carry.

The row is written before delivery is attempted and is never removed when delivery fails.
At-most-once is the correct guarantee here, because a notifier that retries a failed delivery every five minutes is worse than one that misses an event.
`delivered` records which of the two happened so a later session can measure the failure rate.

`SqliteLatestQuotaReader` guards every query with a table probe because a real database may hold either provider's tables alone.
The new table follows that rule.

## First run

An empty table on a database that already holds history would deliver one notification per historical re-issue at once.
The first run therefore records every existing re-issue as already handled, with `delivered` set to `0`, and delivers nothing.
Only re-issues observed after that first run reach the operator.

The table's existence is what later runs read as "the backfill finished", so creating it and filling it share one transaction.
As two statements a run could die between them and the next run would read the empty table as an established one, which is the burst this section exists to prevent.
Emptiness cannot stand in for the test either: a first run that finds no re-issues leaves the table empty, and treating that as unfinished would swallow the first real re-issue instead.

## Privacy

The notification text carries the provider name, the window name, and the used percentage rounded to one decimal place.
A stored percentage is a SQLite real that carries float noise, so it is rounded rather than printed: the live database holds `56.00000000000001` for one real Claude re-issue.
It carries no session key, no database path, no working path, and no raw provider payload, which matches the contract the rest of the connector already holds.

## Non-goals

Threshold crossing notifications, push or relay delivery, mobile UI, a persistent daemon, notification history inspection, retry after a failed delivery, and automatic installation of the schedule.

## Acceptance criteria

1. A test proves a re-issue that has no stored row delivers one notification and writes one row.
2. A test proves the same re-issue on a second run delivers nothing.
3. A test proves the first run against a database holding history writes rows for every existing re-issue and delivers none.
4. A test proves a delivery failure still writes its row, is reported, and does not stop the remaining notifications.
5. A test proves the command reads a database holding one provider's tables alone without failing.
6. A test proves the notification text contains no session key and no filesystem path.
7. A test proves a percentage carrying float noise renders rounded.
8. A test proves a re-issue arriving after a backfill that recorded nothing is still announced.
9. The command changes no file under `~/.claude` or `~/.codex`.
