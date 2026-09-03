# Mobile State Screen Verification

## Scope

This note records how the screen specified in `docs/specs/2026-09-03-mobile-state-screen.md` was verified on 2026-09-03.
It quotes the operator's quota figures only where they are the evidence, which is what the export publishes anyway.

## The contract holds end to end

This is the check the monorepo exists for, and it was run rather than assumed: the built connector wrote a document from the live database, and the app's own parser read that exact file.

Every field landed where the spec says it should:

| Provider | Window | Used | Boundary | Deadline shown | Projection |
| --- | --- | ---: | --- | --- | --- |
| Claude | `fiveHour` | 10% | fixed | yes | 79.7% at reset |
| Claude | `sevenDay` | 71% | fixed | yes | runs out 2026-09-04 12:23 KST |
| Codex | `codex:primary` | 79% | fixed | yes | runs out 2026-09-04 15:57 KST |
| Codex | second bucket, primary | 0% | sliding | no | withheld, 280 observations |
| Codex | second bucket, secondary | 0% | sliding | no | withheld, 280 observations |

Both sliding windows report no deadline and carry withheld projections, which is the case that would have gone wrong had the client re-derived any of this.
The freshly written document was not stale, as expected.

The check itself was a throwaway test against a scratch path and was deleted rather than committed, because a committed version would depend on a path outside the repository.

## The tests discriminate

The screen suite passed on its first run, which is weak evidence on its own.

Rewriting `_boundaryLine` so a sliding window draws a countdown from its reset time, which is exactly what a naive client does, failed two assertions in the sliding case: two countdowns were found where one was expected, and the sentence saying the reset time is not a deadline disappeared.
The original was restored and the suite passed again.

## What the client is allowed to compute

One thing: the document's age. Everything else is read from the document, because the Mac already settled it from history the client does not have.

That split is why the staleness threshold is the only number in the client that is not in the document. It is two capture intervals, so ten minutes.

## A dependency was added

`path_provider` resolves the app's documents directory.
There is no way to find that directory from `dart:io`, and the alternative is a platform channel doing the same thing by hand, so the package is the smaller option.
It is the only dependency the app has beyond Flutter itself.

## Gates

`dart format --set-exit-if-changed`, `flutter analyze` and `flutter test` passed for `apps/mobile` at 20 tests, and cspell passed over every tracked file.
The connector's own gates were untouched by this change.

## Not deployed

The app has not been run on a simulator or a device.
The document source is the app's documents directory, so a simulator run needs a document copied into the app container; the iCloud container replaces that path resolution and is configured with app signing.
