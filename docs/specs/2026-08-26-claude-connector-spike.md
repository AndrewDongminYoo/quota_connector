# Claude Connector Spike

## Status

Approved in the 2026-08-26 conversation as the first delivery of the iOS-first personal connector project.

## Goal

Prove that a local Dart CLI can ingest a Claude Code status-line event, normalize 5-hour and 7-day quota state, and durably store a privacy-minimal snapshot without changing the current Claude configuration.

## Scope

The spike creates a Dart workspace with `packages/quota_core` and `apps/connector`.
The connector receives one JSON event through standard input with `session_id`, optional `rate_limits.five_hour`, and optional `rate_limits.seven_day` fields.
Each quota window can contain `used_percentage` and `resets_at`.

The CLI command is `ingest-claude-statusline`.
It accepts `--database <absolute-path>` and an optional `--observed-at <ISO-8601 timestamp>`.
It writes a JSON acknowledgement to standard output and returns a non-zero exit code for malformed JSON or an out-of-range quota percentage.

## Privacy contract

The database must never contain the raw `session_id`, prompt text, source code, repository name, absolute working directory, OAuth credentials, or a complete source event.
The connector derives a stable session key with HMAC-SHA256 using a random installation secret stored as binary metadata in the selected local SQLite database.
The secret is local-only and is never included in CLI output.

## Storage contract

SQLite is the durable store for the spike because it supports atomic writes, inspection, and later retention queries without a separate process.
The `quota_snapshots` table stores provider, HMAC session key, observation time, and nullable 5-hour and 7-day percentage and reset-time columns.
The schema stores timestamps as UTC epoch milliseconds.

The connector accepts a missing quota window and persists null values for that window.
It rejects non-finite or out-of-range percentages rather than silently clamping them.
It accepts an omitted `resets_at` value as null.
It accepts only ISO-8601 `resets_at` strings in this spike, because that is the documented input shape under evaluation.
This sentence is superseded: the status line was measured on 2026-08-31 sending epoch-second integers, and the connector now accepts both shapes.
See `docs/notes/2026-08-31-claude-statusline-contract-correction.md`.

## Error and lifecycle behavior

The CLI is allowed to fail for invalid input.
The eventual status-line wrapper must catch and ignore that failure so the visible status line remains usable.
This spike does not install that wrapper or modify `~/.claude/hooks/statusline.cjs`.

Snapshot writes are coalescible because a newer quota snapshot supersedes an older one.
Lifecycle events such as `Stop` and `SessionEnd` are intentionally excluded because their durable delivery and recovery rules require a separate session-state task.

## Non-goals

The spike excludes Codex App Server integration, direct OAuth usage polling, a persistent daemon, Unix sockets, launchd, relay or push delivery, mobile UI, widgets, alerts, retention cleanup, and Agent Cat removal.

When launchd is introduced in a later task, its plist interpreter, trigger, exit status, and expected artifact must be verified through the scheduler itself.
Its stderr and state artifacts must have explicit rotation or retention bounds.

## Acceptance criteria

1. A unit test proves that a valid fixture produces the expected normalized quota values and a non-raw session key.
2. A unit test proves that missing quota windows remain non-fatal and normalize to null.
3. A unit test proves that an invalid percentage is rejected.
4. A storage test proves that the persisted row contains the normalized values and no raw session identifier.
5. A process-level CLI test proves that fixture input produces a successful acknowledgement and a queryable SQLite database.
6. No file under `~/.claude`, `~/.codex`, or `~/.agentcat` changes during this spike.
