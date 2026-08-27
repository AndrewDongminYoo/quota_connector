# Agent Connector UI

Agent Connector UI is a privacy-minimal personal usage connector for Claude and Codex.
The first implementation milestone ingests Claude Code status-line quota snapshots into local SQLite storage.

## Current scope

The connector accepts fixture-compatible Claude status-line JSON, normalizes 5-hour and 7-day quota fields, replaces the raw session identifier with an installation-keyed HMAC, and stores the result locally.

The Claude status-line passthrough sends only the normalized quota input to the connector and forwards the original JSON to the existing renderer byte-for-byte.
Connector failures and a 250ms connector timeout do not change the renderer input or the passthrough exit code.

The adapter is not installed and Claude settings remain unchanged.
The milestone does not start a background daemon, call provider or relay APIs, send notifications, or include mobile UI.

## Verify locally

```sh
cd packages/quota_core && dart analyze && dart test
cd apps/connector && dart analyze && dart test
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
dart build cli --target apps/connector/bin/quota_connector.dart --output <temporary directory>
```

`sqlite3 3.5.2` uses a native code asset, so the deployable command is a CLI bundle containing `bundle/bin/quota_connector` and `bundle/lib/libsqlite3.dylib`.
Do not deploy only the executable or replace this command with `dart compile exe`.

The tested pipeline shape is:

```sh
node <absolute adapter path> --connector <bundle executable path> --database <absolute database path> | node "$HOME/.claude/hooks/statusline.cjs"
```

## Measured behavior

Measured on 2026-08-27 with Node.js 24.19.0 and Dart 3.13.1.
These observations are local measurements rather than latency targets.

The connector transport used one cold call, five warm-up calls, 100 sequential samples, 80 samples in ten batches at concurrency 8, and 100 connector-unavailable samples.
The cold call took 83.3ms.

| Transport path | p50 | p95 | Worst |
| --- | ---: | ---: | ---: |
| Sequential adapter | 40.4ms | 66.8ms | 127.2ms |
| Overlapping adapter | 78.6ms | 100.2ms | 105.5ms |
| Connector unavailable | 25.5ms | 28.6ms | 80.1ms |

A 100ms SQLite busy timeout persisted all 236 expected snapshots in the repeated and overlapping run.

The renderer comparison used 50 samples per path and kept the rendered output byte-identical.

| Renderer path | p50 | p95 | Worst |
| --- | ---: | ---: | ---: |
| Existing renderer | 42.9ms | 47.3ms | 48.8ms |
| Adapter and renderer | 78.2ms | 83.4ms | 140.5ms |
| Unavailable connector and renderer | 67.3ms | 72.5ms | 79.2ms |

## Ingestion spike verification

Verified on 2026-08-27 with Dart 3.13.1:

- `packages/quota_core`: 3 tests passed and `dart analyze` found no issues.
- `apps/connector`: 6 tests passed and `dart analyze` found no issues.
- The Node.js passthrough suite passed 4 tests.
- The CLI fixture returned `accepted: true`, persisted the expected quota values, and the database byte scan found no raw test session ID.

## License boundary

This repository is an independent implementation.
It does not copy Agent Cat Connectors source code, schemas, fixtures, scripts, or product-specific APIs.
