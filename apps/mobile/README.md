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

## What it shows

Each window's used percentage, and two things the Mac already decided:

- Whether its reset time is a real deadline. A window whose boundary slides with the clock gets no countdown, because a countdown drawn from it would never reach zero.
- Whether the current pace runs out before the window turns over. When it does, that is the window's headline; when the projection was withheld, the screen says why and shows how many observations it had.

The screen computes exactly one thing itself: how old the document is, which decides whether the Mac has stopped reporting. That failure is silent by construction, so a stale document is called out rather than rendered as if current.
A provider whose capture is failing is reported separately, because a failing capture means the Mac is awake and one provider's collection is broken, which is a different problem from nothing running at all.

An unknown `schemaVersion` is refused rather than rendered, naming both versions. A confident wrong quota number is worse than an admitted gap.

## Status

The document source is the app's own documents directory, so a simulator run can be handed a real exported document.

## Apple configuration

A simulator build can use the example identity without a development team.
To configure a device, copy `ios/Flutter/Signing.local.xcconfig.example` to the ignored `ios/Flutter/Signing.local.xcconfig`.
Set `DEVELOPMENT_TEAM`, `QUOTA_BUNDLE_ID` and `QUOTA_ICLOUD_CONTAINER` to the identifiers provisioned for Push Notifications and iCloud Documents.
The container defaults to `iCloud.$(QUOTA_BUNDLE_ID)`.
The app writes its push registration in that container.
Configure the [connector](../../README.md#optional-apple-configuration) with the same container and topic.
