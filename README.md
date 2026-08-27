# Agent Connector UI

Agent Connector UI is a privacy-minimal personal usage connector for Claude and Codex.
The first implementation milestone ingests Claude Code status-line quota snapshots into local SQLite storage.

## Current scope

The connector accepts fixture-compatible Claude status-line JSON, normalizes 5-hour and 7-day quota fields, replaces the raw session identifier with an installation-keyed HMAC, and stores the result locally.

The milestone does not modify Claude settings, start a background daemon, call provider or relay APIs, send notifications, or include mobile UI.

## Verify locally

```text
apps/connector: dart test
apps/connector: dart run bin/quota_connector.dart ingest-claude-statusline --database <temporary path> < fixture.json
```

Verified on 2026-08-26 with Dart 3.13.1 and SQLite 3.51.0:

- `packages/quota_core`: 3 tests passed and `dart analyze` found no issues.
- `apps/connector`: 5 tests passed and `dart analyze` found no issues.
- The CLI fixture returned `accepted: true`, persisted the expected quota values, and the database byte scan found no raw test session ID.

## License boundary

This repository is an independent implementation.
It does not copy Agent Cat Connectors source code, schemas, fixtures, scripts, or product-specific APIs.
