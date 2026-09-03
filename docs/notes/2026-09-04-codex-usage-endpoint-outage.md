# Codex Usage Endpoint Outage

## Scope

This note records a Codex capture outage that began on 2026-09-03 and what the diagnosis ruled out.
It also records the export schedule installed on the same night, because the outage is what the schedule first carried.

## The outage

Codex capture stopped succeeding at 2026-09-03 23:48 KST. The last complete capture was 23:43.
Every attempt since records `app_server_rate_limits_read_failed`, which is the category the spike spec assigned to a failed `account/rateLimits/read`.

Running the App Server handshake by hand returns the reason the connector deliberately does not store:

```log
failed to fetch codex rate limits: GET https://chatgpt.com/backend-api/wham/usage failed: 404 Not Found
```

A second endpoint fails the same way in the same run:

```log
failed to refresh available models: unexpected status 404 Not Found, url: https://chatgpt.com/backend-api/codex/models?client_version=0.152.1
```

## What it is not

**Not authentication.** A rejected credential returns 401 or 403; both of these are 404, and two unrelated paths under `backend-api` fail together.

**Not the client version, which is the hypothesis that looked strongest and was wrong.** The models endpoint carries `client_version` in its query string, `0.153.0` had shipped 22 hours before the failures began, and a version-gated change on the server fits that timing exactly.
It was tested rather than assumed: `0.153.0` was downloaded to a scratch directory and run through the identical handshake without touching the installed toolchain. It returns the same 404 on both endpoints, with only the version string in the URL differing.

So upgrading Codex is not the remedy, and the installed `0.152.1` was left alone.

**Not the connector.** It records the failure in the category the spec assigns and keeps running; the capture status reaches the exported document and the client renders it.

The remedy is upstream. Nothing here should be changed in response.

## The export schedule

A third LaunchAgent now runs `export-state` every 300 seconds, matching the capture and notifier cadence, writing to `quota-state.json` beside the database.
Until the iCloud container exists that path is local, and moving to the container changes the plist argument alone.

Installing it required replacing the CLI bundle, because the bundle in place predated `export-state` and answered `unsupported_command`.
Both existing jobs were booted out and bootstrapped again for the new signature, and the Codex job's `last exit code = 1` afterwards is the upstream 404 rather than a signing failure: it spawned, ran, and wrote a capture row, and `launchctl print` shows neither `OS_REASON_CODESIGNING` nor a spawn failure.

The document the scheduled job wrote on its first run carries the outage:

```json
"capture": { "status": "failed", "error": "app_server_rate_limits_read_failed" }
```

The output file was deleted before the job was bootstrapped, so the document that appeared is the job's work rather than an earlier manual run.

## What the outage exposed

Nothing told the operator that Codex capture had been failing for half an hour.
The notifier fires on quota re-issues alone, so a provider going dark is silent until someone opens the app or reads the database.
That is a gap in the product rather than a defect in any of these parts, and it is recorded here rather than acted on.
