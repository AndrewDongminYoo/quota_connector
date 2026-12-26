# Agent Connector UI

## Scope

Build a privacy-minimal personal connector for Claude and Codex usage state.
The repository contains the connector CLI (`apps/connector`), the QuotaBar macOS app (`apps/macos`), the Flutter client (`apps/mobile`) and the shared parsers (`packages/quota_core`).
Do not add new mobile UI, push relay, launchd installation, network calls or provider integrations until a separately approved task requires them.
Do not add automatic edits to `~/.claude` or `~/.codex` until a separately approved task requires them.

## Data handling

Never persist or transmit prompt text, source code, repository names, absolute working paths, OAuth credentials, or raw session IDs.
Persist an installation-keyed HMAC of `session_id` only when session correlation is necessary.
Keep the installation key as binary SQLite metadata in the explicitly selected local database during the spike.

## Engineering

Use Dart packages under `packages/` and applications under `apps/`.
The Flutter client at `apps/mobile` is deliberately outside the root pub workspace: it depends on the exported document rather than on any package in it, and membership would put Flutter SDK packages into the single root lockfile the connector's own CI resolves.
Write a failing behavioral test before production Dart code.
Use SQLite through the Dart `sqlite3` package for durable connector state; do not shell out to the `sqlite3` executable.
Keep the status-line caller fail-open: an ingest failure must not alter its rendered output.

## Verification

Run `dart test` for the affected package after every behavior change.
Run the CLI against a fixture and inspect only normalized SQLite fields before claiming ingestion works.
Use the tracked Trunk configuration in `.trunk/trunk.yaml`, and keep its `--monitor=false` option.
