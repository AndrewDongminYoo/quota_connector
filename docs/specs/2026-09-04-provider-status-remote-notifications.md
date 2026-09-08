# Provider Status Remote Notifications

## Status

Approved on 2026-09-04 as the first remote notification delivery for the iPhone client.
The approval covers APNs delivery from the operator's Mac for provider-reported service state only.
It also covers automatic device registration through an iCloud Documents container in the operator's account.

This spec supersedes the notification non-goal in `docs/specs/2026-09-04-provider-status-capture.md` for this bounded delivery.
It does not change the provider status capture contract.

Oracle returned `[no precedent found]` for state authority and notification deduplication in this personal project.
This design therefore establishes new project precedent.

## Goal

Tell the operator on the iPhone lock screen when a watched provider component enters an incident and when that provider recovers.
The notification must arrive through APNs when the app is not running.

The provider status page is the only incident authority.
Capture failures, stale data, malformed responses, missing-only responses, and local quota failures must not become outage notifications.

## Delivery boundary

The Mac is the APNs provider.
The system has no hosted relay, account service, or mobile background poller.

The existing five-minute provider status capture remains responsible for network reads and durable snapshots.
A new `monitor-provider-status` command reads those snapshots, evaluates transitions, and sends one grouped APNs request when required.
The monitor does not fetch a status page itself.
Production scheduling runs the monitor every five minutes after the capture step.
The repository documents this schedule but does not install or replace it automatically.

The iPhone only registers for remote notifications and writes its latest registration to iCloud Documents.
The iPhone does not derive provider state.

## Watched provider state

Each provider has one notification state:

- `operational`
- `incident`

The state is derived from the watched components defined in `docs/specs/2026-09-04-provider-status-capture.md`.
Any reported watched component whose status is not `operational` is incident evidence.
An unknown provider status remains incident evidence because the capture stores unknown values unchanged.

A poll is fresh when its observation time is less than 10 minutes old at monitor execution time.
A stale poll cannot initialize or change notification state.

### Initial state

When no notification state exists:

- A fresh, complete, all-operational poll establishes `operational` without a notification.
- A fresh poll with actual incident evidence establishes `incident` and creates one incident notification attempt.
- A failed, stale, or missing-only poll does not establish a state.

A degraded poll can establish `incident` only when at least one watched component is present and non-operational.
A degraded poll with no incident evidence is missing-only and cannot establish a state.

### Incident transition

An `operational` provider changes to `incident` when a fresh poll contains actual incident evidence.
The monitor creates one incident notification attempt for that transition.

Changes to components or severity during an active incident do not create another transition.
A repeated incident poll does not create another notification attempt.

### Recovery transition

An `incident` provider changes to `operational` only when a fresh, complete poll includes the full watched component set and every watched component is `operational`.
The monitor creates one recovery notification attempt for that transition.

A failed poll preserves `incident`.
A degraded poll preserves `incident`, even when all reported components are operational.
A missing-only poll preserves `incident`.

## Transition storage

SQLite stores the current notification state independently from provider status snapshots.
The implementation adds a provider state table and a grouped delivery-attempt table.

The provider state table stores:

- Provider identifier.
- Current state.
- Observation time that established the state.
- Transition time.

The grouped attempt table stores:

- Attempt identifier.
- Attempt time.
- Number of provider transitions in the request.
- Delivery result as `0` or `1`.
- A safe error category when delivery fails.

The tables must not store the APNs device token, APNs response body, signing key, iCloud path, or rendered notification body.

The monitor claims all transitions for one cycle in one SQLite transaction immediately before it starts the APNs request.
The transaction updates each provider state and inserts one grouped attempt with `delivered = 0`.

If APNs accepts the request, the monitor updates the attempt to `delivered = 1`.
If the request fails or the result is uncertain, the attempt stays at `delivered = 0`.
The updated provider state prevents a retry on the next monitor run.

This behavior provides at-most-once send attempts, not guaranteed delivery.

## Registration document

The iPhone app uses Push Notifications and an iCloud Documents container in the operator's account.
The container publishes its Documents folder to iCloud Drive as `Quota Mobile`.
The registration document is visible in Files and Finder and can be opened through their document interfaces.
This setting does not create a public sharing link.
The monitor keeps the device token out of SQLite and command output.
The implementation uses the container identifier `iCloud.kr.donminzzi.quotaconnector`.

After notification permission is authorized, the app registers with APNs on each launch.
The app converts the returned binary token to lowercase hexadecimal text.
The app atomically replaces `push-registration.json` in the iCloud Documents container.

The document has this contract:

```json
{
  "schemaVersion": 1,
  "deviceToken": "0123456789abcdef",
  "environment": "development",
  "registeredAt": "2026-09-04T00:00:00.000Z"
}
```

`environment` is `development` or `production`.
`registeredAt` is an RFC 3339 UTC timestamp.
The document contains no prompt text, source code, repository name, working path, credential, or session identifier.

The Mac derives the production registration location from the fixed iCloud container identifier.
An explicit registration-file override is available only for local tests and manual development runs.
The command output must not print either resolved path.

If the registration document is absent or invalid, the monitor does not claim a transition.
A later run can notify a still-fresh incident after registration becomes available.

An APNs `Unregistered` response is a safe delivery category.
The monitor must not persist or print the rejected token.

## iPhone setup experience

The Flutter app adds one contextual `Enable outage alerts` setup action.
The action calls a native `PushRegistrationCoordinator` through a platform channel.

The native coordinator is responsible for:

- Requesting notification authorization after the operator selects the setup action.
- Registering with APNs after authorization.
- Receiving the APNs device token.
- Writing the registration document atomically.
- Returning safe setup state to Flutter.

Flutter shows these states separately:

- Notification permission.
- APNs registration.
- iCloud registration-file storage.

The app name remains `Quota Mobile`.
The current quota document source remains unchanged.
The app adds no background task and no direct provider network request.

## APNs credentials

The Mac reads the APNs signing key and its metadata from macOS Keychain.
The metadata includes the Apple team identifier, key identifier, and APNs topic.
The APNs topic is the app bundle identifier `kr.donminzzi.quotaconnector`.

The connector signs provider tokens with ES256.
It reuses a provider token for 20 minutes through a Keychain-backed cache.
The signing key, cached provider token, and registration token never enter SQLite.

The implementation adds the Dart `http2` package for the APNs HTTP/2 connection.
It adds the Dart `jose` package for ES256 provider-token signing.
The implementation must regenerate the root lockfile with the repository's normal Dart dependency command.

## APNs request

The registration environment selects the endpoint:

| Environment   | Endpoint                     |
| ------------- | ---------------------------- |
| `development` | `api.sandbox.push.apple.com` |
| `production`  | `api.push.apple.com`         |

Each delivery uses the device path `/3/device/<deviceToken>`.
The request sets `apns-push-type` to `alert` and `apns-topic` to the app bundle identifier.
The request uses one stable collapse identifier for provider-status notifications.
The request expires 10 minutes after the attempt time.

The payload contains an alert body only.
It contains no custom sound, badge, mutable-content flag, provider payload, or background data.

One provider incident renders as:

```plaintext
Claude reports a service issue: Claude Code (degraded performance).
```

One provider recovery renders as:

```plaintext
Claude recovered.
```

When one monitor cycle contains multiple transitions, the command creates one alert body with one line per provider transition.
The command uses a deterministic provider order.
It does not set an explicit alert title, so iOS uses the app identity for the notification header.

## Command

```sh
quota_connector monitor-provider-status --json --database <absolute path> [--registration-file <absolute path>]
```

Production registration discovery uses the operator's iCloud Drive container.
Local development can add an explicit registration-file override.
Production scheduling does not use the override.

The JSON result reports safe counts and categories only.
It must not contain the device token, signing material, APNs response body, or iCloud path.

Provider status storage must remain successful when APNs configuration or delivery fails.
The existing capture command remains independent from the monitor command.

## Failure handling

The monitor does not claim a transition when any required local input is unavailable before the APNs request starts.
Required local input includes a valid registration document and valid Keychain credentials.

The monitor claims a transition before the first APNs request byte can be sent.
Any failure after that point consumes the transition attempt.

Safe failure categories distinguish registration, credential, connection, HTTP response, and APNs rejection failures.
Categories do not include provider response text or sensitive values.

## Verification strategy

Production Dart code follows a failing behavioral test.
Connector tests use a fake delivery implementation and fixture registration documents.
Tests do not call APNs or Keychain.

Connector behavior tests prove:

1. A first fresh, complete, all-operational poll establishes a silent baseline.
2. A first fresh poll with actual incident evidence creates one incident attempt.
3. An `operational` to `incident` transition creates one incident attempt.
4. A repeated incident creates no attempt.
5. A component or severity change during an incident creates no attempt.
6. A complete all-operational poll creates one recovery attempt.
7. A failed, stale, degraded-all-operational, or missing-only poll preserves the current state.
8. A degraded poll with an actual non-operational watched component can open an incident.
9. Multiple provider transitions in one cycle create one grouped delivery request.
10. A delivery failure leaves `delivered = 0` and creates no retry on the next run.
11. Missing registration or credentials leave the transition unclaimed.
12. Invalid schema, environment, timestamp, or token text makes registration unavailable.
13. Development and production registrations select the correct APNs endpoint.
14. The request contains the required topic, push type, collapse identifier, expiration, and alert payload.
15. SQLite and JSON output contain no device token, key, APNs response body, or iCloud path.

Flutter tests use a mocked platform channel.
They prove that permission, APNs registration, and iCloud storage states render independently.

Native iOS tests prove:

1. A token becomes lowercase hexadecimal text.
2. The coordinator writes the approved JSON shape.
3. A later APNs token atomically replaces the earlier registration.
4. Authorization denial does not register with APNs.
5. Registration and iCloud errors return safe setup states without sensitive details.

The minimum repository verification is:

```sh
dart analyze
dart test -j 1
flutter analyze
flutter test
```

Native iOS tests run locally with `xcodebuild` because the current mobile CI runs on Ubuntu.
Only one heavy mobile job can run at a time on the development Mac.
The operator must approve every install or launch that writes to the daily iPhone.

## Physical-device acceptance

Physical-device acceptance is separate from code implementation and automated verification.
It requires explicit approval for each external or device-changing operation.

The acceptance pass must:

1. Enable the approved Apple capabilities and APNs key outside the repository.
2. Install the signed app on the physical iPhone.
3. Authorize notifications through the in-app setup action.
4. Confirm that the Mac receives the iCloud registration document without exposing its token.
5. Terminate the app.
6. Trigger one fixture-backed incident through the Mac sender.
7. Confirm one incident notification on the lock screen.
8. Trigger one fixture-backed recovery through the Mac sender.
9. Confirm one recovery notification on the lock screen.
10. Confirm that repeated incident and recovery checks create no additional notification attempts.

The implementation phase does not activate Apple Developer capabilities, create APNs keys, import Keychain material, install the app, replace LaunchAgents, or send a real APNs request without later approval.

## Non-goals

- Multiple devices or users.
- Android notifications.
- A hosted push relay.
- Retry after an APNs request starts.
- Notifications for status-feed failures.
- Notifications for local capture failures.
- Notifications for component or severity changes during an active incident.
- iOS background data refresh.
- An app rename.
- Migration of the quota document to iCloud.
- Incident history or charts.
- Automatic Apple Developer configuration.
- Automatic APNs key creation or Keychain import.
- Automatic LaunchAgent installation or replacement.

## References

- [Asking permission to use notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
- [Registering your app with APNs](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns)
- [Sending notification requests to APNs](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)
- [Establishing a token-based connection to APNs](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns)
- [FileManager iCloud container URL](https://developer.apple.com/documentation/foundation/filemanager/url%28forubiquitycontaineridentifier%3A%29)
