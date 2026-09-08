# Provider Status Capture Verification

## Scope

This note records the deployment and end-to-end verification of `docs/specs/2026-09-04-provider-status-capture.md` on 2026-09-04 at commit `81c64d1a9692e046692db4f982faffe9fcce8711`.
The evidence includes only public provider status fields, command acknowledgements, LaunchAgent state, and the exported `service` objects.
It excludes raw session identifiers, credentials, absolute working paths, and quota windows.

## Hosted gates

Both GitHub Actions workflows completed successfully for the exact commit:

- `CI` run `33832883181` passed every step in 6m 57s.
- `Mobile` run `33832883194` passed.

The local gates also passed at the same commit:

- `packages/quota_core`: `dart analyze` and 17 tests passed.
- `apps/connector`: `dart analyze` and 113 tests passed with `dart test -j 1`.
- The passthrough suite passed 4 tests.
- `apps/mobile`: `flutter analyze` and 34 tests passed.
- The Dart format check passed for 42 tracked Dart files.
- CSpell passed for all 90 tracked files.

## Build conditions

The Mac had 10 CPU cores.
Immediately before the CLI build, `uptime` reported load averages of 4.95, 4.36, and 4.33.
The data volume had 47 GiB available.

`dart build cli` generated the executable and `bundle/lib/libsqlite3.dylib`.
The installed files matched the build output by SHA-256:

| File                          | SHA-256                                                            |
| ----------------------------- | ------------------------------------------------------------------ |
| `bundle/bin/quota_connector`  | `5cfdc3049bf345dfdcbb1f72284f9c05533673c8ce1332acbc4f88f10ca709cb` |
| `bundle/lib/libsqlite3.dylib` | `72ad88430c71b83fbebad7cf5c1262f24dd9a136491a88c75b5538e4257e4218` |

The previous bundle remained recoverable in the temporary deployment directory during verification.

## Public feed poll

The new bundle polled both public feeds against a scratch database before installation.
The command returned exit code 0 and this exact acknowledgement:

```json
{
  "accepted": true,
  "providers": {
    "codex": { "status": "complete", "error": null },
    "claude": { "status": "complete", "error": null }
  }
}
```

A read-only Dart script then inspected only the normalized status tables through the `sqlite3` package.
The scratch poll stored one `complete` attempt for each provider and these four components:

| Provider | Component                        | Status        |
| -------- | -------------------------------- | ------------- |
| Claude   | `Claude API (api.anthropic.com)` | `operational` |
| Claude   | `Claude Code`                    | `operational` |
| Codex    | `CLI`                            | `operational` |
| Codex    | `Codex API`                      | `operational` |

The same command ran through the new scheduled LaunchAgent against the live database.
Its `RunAtLoad` execution stored one `complete` attempt for each provider at 2026-09-04 12:31:23 KST and stored the same four operational components.

## Installed LaunchAgents

The bundle replacement first unloaded the three jobs that used the previous executable.
The deployment then installed the new bundle and registered those jobs again.
The status poll uses a fourth LaunchAgent with `RunAtLoad` and `StartInterval` set to 300 seconds.

All four jobs had this final state:

| Label suffix | State       | Last exit code | `OS_REASON_CODESIGNING` |
| ------------ | ----------- | -------------: | ----------------------- |
| `codex`      | not running |              0 | absent                  |
| `notify`     | not running |              0 | absent                  |
| `export`     | not running |              0 | absent                  |
| `status`     | not running |              0 | absent                  |

The jobs are expected to be `not running` between their scheduled invocations.

## Exported schema version 2 document

The installed `export-state` command read the live database and wrote a scratch document.
It returned `{"accepted":true,"providers":2}`.
The document had `schemaVersion` 2 and included the latest independent status poll for both providers:

The installed output file was then updated at 2026-09-04 12:35:35 KST, five minutes after the export LaunchAgent's `RunAtLoad` execution.
That scheduled document also had `schemaVersion` 2 and the same two `service` objects.

```json
{
  "schemaVersion": 2,
  "providers": [
    {
      "provider": "claude",
      "service": {
        "observedAt": "2026-09-04T03:31:23.857Z",
        "poll": { "status": "complete", "error": null },
        "components": [
          { "name": "Claude API (api.anthropic.com)", "status": "operational" },
          { "name": "Claude Code", "status": "operational" }
        ]
      }
    },
    {
      "provider": "codex",
      "service": {
        "observedAt": "2026-09-04T03:31:23.634Z",
        "poll": { "status": "complete", "error": null },
        "components": [
          { "name": "CLI", "status": "operational" },
          { "name": "Codex API", "status": "operational" }
        ]
      }
    }
  ]
}
```

## Simulator verification

The app was built, installed over the existing app, and launched on the booted iPhone 17 Pro simulator running iOS 26.5.
The verified schema version 2 document was copied into the app's documents directory.
The copied file matched the exported document byte for byte.

The 1206 by 2622 screenshot showed the following state:

- The screen displayed `Updated 1m ago`.
- The `claude` and `codex` provider cards rendered with their quota windows.
- The app did not show the unsupported-schema notice.
- The app did not show a service line because both status polls were complete, every component was operational, and the Codex capture was complete.

No physical iPhone was changed.
The simulator was left with the schema version 2 build and document.

## Verification corrections

The first temporary Dart inspection used a package configuration path that does not exist in this pub workspace.
That command failed before it opened the database.
The second command used the root `.dart_tool/package_config.json` and returned the normalized rows above.

The first simulator copy used a data-container path that changed while the installation completed.
The copy failed without writing the document.
The current data-container path was queried again before the successful copy and launch.
