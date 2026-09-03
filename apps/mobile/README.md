# Quota Mobile

The iOS client for Agent Connector UI.

It reads the document `quota_connector export-state` writes and renders it.
The Mac settles the interpretation, so this app never re-derives whether a reset time is a real deadline or whether the current pace runs out before a window turns over.
`docs/specs/2026-09-03-client-state-export.md` at the repository root owns that contract.

## Not a workspace member

The repository root is a Dart pub workspace holding `packages/quota_core` and `apps/connector`, and this app is deliberately outside it.

The app depends on no package in that workspace: the exported document is the seam, which is why it was built. Membership would buy nothing and would put Flutter SDK packages into the single root lockfile that the connector's own CI resolves, forcing a Flutter install on every run that touches only Dart.

Resolve this app on its own:

```sh
cd apps/mobile && flutter pub get
```

## Verify

```sh
cd apps/mobile && flutter analyze && flutter test
```

## Status

Scaffold only. Reading the exported document needs the iCloud container, whose identifier follows the bundle identifier `com.dongminyu.quotaconnector` and is configured together with app signing.
The home screen says so rather than showing placeholder numbers.
