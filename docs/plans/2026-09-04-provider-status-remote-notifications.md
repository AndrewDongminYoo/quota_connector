# Provider Status Remote Notifications Implementation Plan

<!-- cspell:words pbxproj -->

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver one APNs lock-screen alert when a watched provider enters an incident and one alert when that provider recovers.

**Architecture:** The existing Mac capture remains the status authority.
A new Dart monitor reads the latest SQLite snapshots, claims provider transitions at most once, and sends one grouped APNs request.
The iOS app registers with APNs and atomically publishes its current token through an iCloud Documents container in the operator's account.
The registration document is visible in the `Quota Mobile` folder in Files and Finder.

**Tech Stack:** Dart, SQLite through `sqlite3`, `jose` 0.3.5+2, `http2` 2.3.1, Flutter, Swift, UserNotifications, iCloud Documents, macOS Keychain, XCTest.

**Spec:** `docs/specs/2026-09-04-provider-status-remote-notifications.md`

## Global Constraints

- Treat `provider_status_poll_attempts` and `provider_status_component_snapshots` as the only incident authority.
- Treat a poll as fresh only when it is less than 10 minutes old.
- Send only `operational -> incident` and `incident -> operational` transitions.
- Require a fresh, complete, full-component, all-operational poll for recovery.
- Claim a transition immediately before the APNs request starts.
- Do not retry after the APNs request starts.
- Do not persist or print the device token, signing key, provider token, APNs response body, or iCloud path.
- Keep the current quota document source and the app name `Quota Mobile` unchanged.
- Keep status capture independent from APNs configuration and delivery.
- Use `iCloud.kr.donminzzi.quotaconnector` as the operator's iCloud Drive container identifier.
- Use `kr.donminzzi.quotaconnector` as the APNs topic.
- Use one stable collapse identifier and a 10-minute APNs expiration.
- Do not add a hosted relay, iOS background task, Android notification path, or automatic LaunchAgent installation.
- Do not activate Apple Developer capabilities, create APNs keys, import Keychain material, install on the physical iPhone, or send a real APNs request without separate approval.
- Do not commit or push unless the operator explicitly requests it.

---

## File Map

### Connector files

- Create `apps/connector/lib/src/push_registration.dart` for the registration contract and parser.
- Create `apps/connector/lib/src/push_registration_source.dart` for iCloud discovery and fixture overrides.
- Create `apps/connector/lib/src/provider_status_transition.dart` for transition types and alert rendering.
- Create `apps/connector/lib/src/sqlite_provider_status_transition_store.dart` for state evaluation and atomic claims.
- Create `apps/connector/lib/src/apns_delivery.dart` for delivery contracts and safe result categories.
- Create `apps/connector/lib/src/apns_credentials.dart` for Keychain credential types and ES256 provider-token signing.
- Create `apps/connector/lib/src/keychain_apns_credential_source.dart` for `/usr/bin/security` access and the 20-minute token cache.
- Create `apps/connector/lib/src/apns_request.dart` for endpoint, header, and payload construction.
- Create `apps/connector/lib/src/http2_apns_delivery.dart` for TLS, ALPN, HTTP/2 framing, and safe APNs response mapping.
- Create `apps/connector/lib/src/monitor_provider_status_command.dart` for orchestration and JSON output.
- Modify `apps/connector/bin/quota_connector.dart` to route `monitor-provider-status`.
- Modify `apps/connector/pubspec.yaml` to add `jose` and `http2`.
- Modify `pubspec.lock` through `dart pub get`.
- Add focused tests under `apps/connector/test/` for each new responsibility.

### iOS and Flutter files

- Create `apps/mobile/ios/Runner/PushRegistrationCoordinator.swift` for permission, APNs registration, and atomic iCloud writes.
- Create `apps/mobile/ios/Runner/Runner.entitlements` for Push Notifications and iCloud Documents.
- Create `apps/mobile/ios/RunnerTests/PushRegistrationCoordinatorTests.swift` for native behavior.
- Modify `apps/mobile/ios/Runner/AppDelegate.swift` to own the coordinator and forward APNs callbacks.
- Modify `apps/mobile/ios/Runner.xcodeproj/project.pbxproj` to include the Swift file, entitlements, capabilities, and native test target.
- Create `apps/mobile/lib/src/push_registration.dart` for the platform-channel client and safe setup states.
- Create `apps/mobile/lib/src/push_alerts_setup_card.dart` for the contextual setup UI.
- Modify `apps/mobile/lib/main.dart` to inject the platform-channel client.
- Modify `apps/mobile/lib/src/quota_screen.dart` to render the setup card without changing quota state derivation.
- Add focused Flutter tests under `apps/mobile/test/`.

### Documentation

- Modify `README.md` to document the monitor command, privacy boundary, manual Apple setup, and five-minute schedule.

---

### Task 1: Parse and locate the iCloud registration document

**Files:**

- Create: `apps/connector/lib/src/push_registration.dart`
- Create: `apps/connector/lib/src/push_registration_source.dart`
- Test: `apps/connector/test/push_registration_source_test.dart`

**Interfaces:**

- Produces: `enum ApnsEnvironment { development, production }`.
- Produces: `PushRegistration(deviceToken, environment, registeredAt)`.
- Produces: `PushRegistrationAvailable(registration)` or `PushRegistrationUnavailable(category)`.
- Produces: `PushRegistrationSource.load({String? overridePath})`.

- [ ] **Step 1: Write failing parser and discovery tests**

Add tests for the approved JSON shape, both environments, lowercase hexadecimal validation, schema rejection, timestamp rejection, missing files, and the local override.
Use a temporary directory and this valid fixture:

```json
{
  "schemaVersion": 1,
  "deviceToken": "0123456789abcdef",
  "environment": "development",
  "registeredAt": "2026-09-04T00:00:00.000Z"
}
```

Assert that failure results contain only `registration_missing` or `registration_invalid`.
Assert that no result string contains the token or resolved path.

- [ ] **Step 2: Run the focused test and verify failure**

```sh
cd apps/connector && dart test test/push_registration_source_test.dart -j 1
```

Expected: FAIL because `PushRegistrationSource` does not exist.

- [ ] **Step 3: Implement the minimal registration contract**

```dart
enum ApnsEnvironment { development, production }

final class PushRegistration {
  const PushRegistration({
    required this.deviceToken,
    required this.environment,
    required this.registeredAt,
  });

  final String deviceToken;
  final ApnsEnvironment environment;
  final DateTime registeredAt;
}

abstract interface class PushRegistrationSource {
  PushRegistrationLoadResult load({String? overridePath});
}

sealed class PushRegistrationLoadResult {
  const PushRegistrationLoadResult();
}

final class PushRegistrationAvailable extends PushRegistrationLoadResult {
  const PushRegistrationAvailable(this.registration);
  final PushRegistration registration;
}

final class PushRegistrationUnavailable extends PushRegistrationLoadResult {
  const PushRegistrationUnavailable(this.category);
  final String category;
}
```

Accept only schema version `1`.
Accept only a non-empty, even-length, lowercase hexadecimal device token.
Require `registeredAt` to parse as UTC.
Derive the production path from `iCloud.kr.donminzzi.quotaconnector` without printing it.
Use the override only when the caller supplies it.

- [ ] **Step 4: Run the focused test and verify pass**

```sh
cd apps/connector && dart test test/push_registration_source_test.dart -j 1
```

Expected: PASS.

### Task 2: Read Keychain credentials and sign cached APNs provider tokens

**Files:**

- Create: `apps/connector/lib/src/apns_credentials.dart`
- Create: `apps/connector/lib/src/keychain_apns_credential_source.dart`
- Modify: `apps/connector/pubspec.yaml`
- Modify: `pubspec.lock`
- Test: `apps/connector/test/keychain_apns_credential_source_test.dart`
- Test: `apps/connector/test/apns_provider_token_signer_test.dart`

**Interfaces:**

- Produces: `ApnsCredentials(teamId, keyId, topic, signingKeyPem)`.
- Produces: `ApnsAuthorizationToken(value, issuedAt)`.
- Produces: `ApnsCredentialSource.load(now)` as `ApnsAuthorizationAvailable(token)` or `ApnsAuthorizationUnavailable(category)`.
- Produces: `ApnsProviderTokenSigner.sign(credentials, issuedAt)`.
- Consumes: An injectable process runner for `/usr/bin/security`.

- [ ] **Step 1: Add `jose` and regenerate the lockfile**

Add this dependency to `apps/connector/pubspec.yaml`:

```yaml
jose: 0.3.5+2
```

```sh
dart pub get
```

Expected: `pubspec.lock` resolves `jose` 0.3.5+2.

- [ ] **Step 2: Write failing Keychain and signer tests**

Use a fake process runner.
Prove that the source reads fixed generic-password accounts under service `kr.donminzzi.quotaconnector.apns`.
Use these accounts:

```plaintext
team-id
key-id
topic
signing-key
provider-token
provider-token-issued-at
```

Prove that a cached token younger than 20 minutes is reused.
Prove that an older token is replaced.
Prove that process failures return `credential_unavailable` without command output.
Decode the generated JWT and assert `alg = ES256`, `kid`, `iss`, and integer `iat`.

- [ ] **Step 3: Run focused tests and verify failure**

```sh
cd apps/connector && dart test test/keychain_apns_credential_source_test.dart test/apns_provider_token_signer_test.dart -j 1
```

Expected: FAIL because the credential source and signer do not exist.

- [ ] **Step 4: Implement ES256 signing**

```dart
final key = JsonWebKey.fromPem(
  credentials.signingKeyPem,
  keyId: credentials.keyId,
);
final builder = JsonWebSignatureBuilder()
  ..setProtectedHeader('kid', credentials.keyId)
  ..jsonContent = {
    'iss': credentials.teamId,
    'iat': issuedAt.millisecondsSinceEpoch ~/ 1000,
  };
builder.addRecipient(key, algorithm: 'ES256');
return builder.build().toCompactSerialization();
```

Do not include the token or key in exception text.

- [ ] **Step 5: Implement Keychain reads and the token cache**

Invoke `/usr/bin/security find-generic-password -s <service> -a <account> -w` for reads.
Use `security add-generic-password -U -s <service> -a <account> -w` only when the monitor creates a replacement provider token.
Keep `-w` as the final argument and write the value to the process standard input when `security` prompts.
Never place a signing key or provider token in process arguments.
Capture process output in memory and never forward it to JSON output or logs.
Write the token and issue time only after signing succeeds.

- [ ] **Step 6: Run focused tests and verify pass**

```sh
cd apps/connector && dart test test/keychain_apns_credential_source_test.dart test/apns_provider_token_signer_test.dart -j 1
```

Expected: PASS.

### Task 3: Build and send the HTTP/2 APNs request

**Files:**

- Create: `apps/connector/lib/src/apns_request.dart`
- Create: `apps/connector/lib/src/http2_apns_delivery.dart`
- Modify: `apps/connector/pubspec.yaml`
- Modify: `pubspec.lock`
- Test: `apps/connector/test/apns_request_test.dart`
- Test: `apps/connector/test/http2_apns_delivery_test.dart`

**Interfaces:**

- Consumes: `PushRegistration`, `ApnsAuthorizationToken`, and `ApnsDelivery`.
- Produces: `ApnsRequest(host, path, headers, body)`.
- Produces: `Http2ApnsDelivery`.
- Produces: An injectable `ApnsHttp2Transport` boundary for tests.

- [ ] **Step 1: Add `http2` and regenerate the lockfile**

Add this dependency to `apps/connector/pubspec.yaml`:

```yaml
http2: 2.3.1
```

```sh
dart pub get
```

Expected: `pubspec.lock` resolves `http2` 2.3.1 and retains `jose` 0.3.5+2.

- [ ] **Step 2: Write failing request-construction tests**

Assert these environment mappings:

```plaintext
development -> api.sandbox.push.apple.com
production -> api.push.apple.com
```

Assert these request properties:

```plaintext
:method = POST
:scheme = https
:path = /3/device/<deviceToken>
authorization = bearer <providerToken>
apns-push-type = alert
apns-topic = kr.donminzzi.quotaconnector
apns-collapse-id = provider-status
apns-expiration = attemptedAt epoch seconds + 600
content-type = application/json
```

Assert that the JSON payload is exactly an `aps.alert.body` object.
Assert that it contains no title, sound, badge, mutable-content, or custom data.

- [ ] **Step 3: Write failing delivery-result tests**

Use a fake `ApnsHttp2Transport`.
Map HTTP 200 to delivered.
Map an APNs `Unregistered` response to `apns_unregistered` without retaining the response body.
Map other APNs rejection, HTTP, connection, and protocol failures to fixed categories.
Assert that `toString()` values do not reveal the token or response body.

- [ ] **Step 4: Run focused tests and verify failure**

```sh
cd apps/connector && dart test test/apns_request_test.dart test/http2_apns_delivery_test.dart -j 1
```

Expected: FAIL because the APNs request and delivery classes do not exist.

- [ ] **Step 5: Implement HTTP/2 transport**

Open TLS with `SecureSocket.connect` and ALPN protocol `h2`.
Wrap the socket with `ClientTransportConnection.viaSocket`.
Create one stream with `makeRequest`.
Send the UTF-8 JSON body with `DataStreamMessage`.
Collect the response status and bounded response bytes in memory.
Finish the stream and connection in `finally` blocks.

- [ ] **Step 6: Run focused tests and verify pass**

```sh
cd apps/connector && dart test test/apns_request_test.dart test/http2_apns_delivery_test.dart -j 1
```

Expected: PASS without a network request.

### Task 4: Evaluate and atomically claim provider transitions

**Files:**

- Create: `apps/connector/lib/src/provider_status_transition.dart`
- Create: `apps/connector/lib/src/sqlite_provider_status_transition_store.dart`
- Test: `apps/connector/test/sqlite_provider_status_transition_store_test.dart`

**Interfaces:**

- Consumes: Existing provider poll and component tables.
- Produces: `ProviderNotificationState`, `ProviderStatusTransitionKind`, and `ProviderStatusTransition`.
- Produces: `ProviderStatusClaim(attemptId, transitions)`.
- Produces: `SqliteProviderStatusTransitionStore.applyLatest(now, allowNotificationClaims)` as `ProviderStatusApplicationResult(claim, pendingTransitionCount)`.
- Produces: `markDelivered(attemptId)` and `markFailed(attemptId, category)`.

- [ ] **Step 1: Write failing state-machine tests**

Cover these exact cases with fixed UTC times around the 10-minute boundary:

```plaintext
no state + fresh complete normal -> silent operational baseline
no state + fresh actual incident -> one incident claim
operational + fresh actual incident -> one incident claim
incident + repeated incident -> no claim
incident + changed component or severity -> no claim
incident + fresh complete full normal -> one recovery claim
incident + failed poll -> preserve incident
incident + degraded all reported normal -> preserve incident
incident + missing-only poll -> preserve incident
operational + degraded actual incident -> one incident claim
stale poll -> no initialization and no transition
two provider transitions -> one attempt with two transitions
allowNotificationClaims false -> silent baselines apply but alerting transitions remain unclaimed
```

Assert that the new tables contain no token, body, response, key, or path columns.

- [ ] **Step 2: Run the focused test and verify failure**

```sh
cd apps/connector && dart test test/sqlite_provider_status_transition_store_test.dart -j 1
```

Expected: FAIL because `SqliteProviderStatusTransitionStore` does not exist.

- [ ] **Step 3: Implement transition types and tables**

```dart
enum ProviderNotificationState { operational, incident }
enum ProviderStatusTransitionKind { incident, recovered }
```

```sql
CREATE TABLE IF NOT EXISTS provider_status_notification_states (
  provider TEXT PRIMARY KEY,
  state TEXT NOT NULL CHECK (state IN ('operational', 'incident')),
  observed_at_ms INTEGER NOT NULL,
  transitioned_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS provider_status_push_attempts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  attempted_at_ms INTEGER NOT NULL,
  transition_count INTEGER NOT NULL CHECK (transition_count > 0),
  delivered INTEGER NOT NULL CHECK (delivered IN (0, 1)),
  error_category TEXT
);
```

Read the latest poll for each provider inside the transaction that applies baselines and claims transitions.
Insert one attempt row for all claimed transitions in the cycle.
Set `delivered = 0` before the method returns the claim.

- [ ] **Step 4: Implement delivery-result updates**

Use parameterized SQL.
Allow `markDelivered` to set `delivered = 1` and clear the category.
Allow `markFailed` to keep `delivered = 0` and store only a fixed safe category.
Reject updates for an unknown attempt identifier.

- [ ] **Step 5: Run the focused test and verify pass**

```sh
cd apps/connector && dart test test/sqlite_provider_status_transition_store_test.dart -j 1
```

Expected: PASS.

### Task 5: Render grouped alerts and orchestrate the monitor

**Files:**

- Create: `apps/connector/lib/src/apns_delivery.dart`
- Create: `apps/connector/lib/src/monitor_provider_status_command.dart`
- Modify: `apps/connector/lib/src/provider_status_transition.dart`
- Test: `apps/connector/test/monitor_provider_status_command_test.dart`

**Interfaces:**

- Consumes: `PushRegistrationSource`, `ApnsCredentialSource`, and `SqliteProviderStatusTransitionStore`.
- Produces: `ApnsDelivery.send(registration, authorizationToken, body, attemptedAt)`.
- Produces: `MonitorProviderStatusCommand.run(arguments)`.
- Produces: `renderProviderStatusAlert(transitions)`.

- [ ] **Step 1: Write failing command tests with fakes**

Use fake registration, credential readiness, transition store, and delivery objects.
Prove that missing registration and missing credentials disable notification claims.
Prove that no transition sends nothing.
Prove the approved incident and recovery text.
Prove that mixed provider transitions render one body in deterministic order.
Prove that success marks the attempt delivered.
Prove that failure records a safe category without restoring provider state.
Prove that JSON output contains counts and safe categories only.

```dart
abstract interface class ApnsDelivery {
  Future<ApnsDeliveryResult> send({
    required PushRegistration registration,
    required ApnsAuthorizationToken authorizationToken,
    required String body,
    required DateTime attemptedAt,
  });
}
```

- [ ] **Step 2: Run the focused test and verify failure**

```sh
cd apps/connector && dart test test/monitor_provider_status_command_test.dart -j 1
```

Expected: FAIL because `MonitorProviderStatusCommand` does not exist.

- [ ] **Step 3: Implement deterministic alert rendering**

Render providers in `codex`, then `claude` order.
Render incident component names in watched-component order.
Replace underscores in status values with spaces.
Join multiple provider sentences with a newline.
Do not add an explicit title.

- [ ] **Step 4: Implement command orchestration**

Parse `--json`, required `--database`, and optional `--registration-file` with existing command conventions.
Call `applyLatest` first with `allowNotificationClaims: false`.
Return without reading Keychain when `pendingTransitionCount` is zero.
Load registration and credentials only when a transition is pending.
Return a safe blocked result when either input is unavailable.
Call `applyLatest` again with `allowNotificationClaims: true` after both inputs are ready.
Use the second call to re-read current state and claim all remaining transitions atomically.
Send one grouped request for a non-empty claim.
Record delivery success or a fixed safe failure category.
Return exit code 0 when no transition is pending or APNs accepts the request.
Return exit code 1 when a pending transition is blocked or delivery fails.
Return exit code 64 for invalid arguments.

- [ ] **Step 5: Run the focused test and verify pass**

```sh
cd apps/connector && dart test test/monitor_provider_status_command_test.dart -j 1
```

Expected: PASS.

### Task 6: Wire the CLI and prove safe process output

**Files:**

- Modify: `apps/connector/bin/quota_connector.dart`
- Test: `apps/connector/test/monitor_provider_status_cli_test.dart`
- Test: `apps/connector/test/monitor_provider_status_command_test.dart`

**Interfaces:**

- Consumes: `MonitorProviderStatusCommand`.
- Produces: The `monitor-provider-status` CLI route.

- [ ] **Step 1: Write a failing CLI test**

Start the real CLI against a temporary SQLite database and a nonexistent registration path inside the temporary directory.
Assert exit behavior and JSON shape for `registration_missing`.
Assert that stdout and stderr omit the database path and registration path.
Assert that the incident remains unclaimed.
This process test must stop before Keychain or APNs access.

- [ ] **Step 2: Run the CLI test and verify failure**

```sh
cd apps/connector && dart test test/monitor_provider_status_cli_test.dart -j 1
```

Expected: FAIL with `unsupported_command`.

- [ ] **Step 3: Add the CLI route**

Import `monitor_provider_status_command.dart`.
Dispatch `monitor-provider-status` before the unsupported-command fallback.
Write exactly one JSON object to stdout.
Set the returned exit code without printing exceptions.

- [ ] **Step 4: Run command and CLI tests**

```sh
cd apps/connector && dart test test/monitor_provider_status_command_test.dart test/monitor_provider_status_cli_test.dart -j 1
```

Expected: PASS.

### Task 7: Register the iPhone with APNs and publish the iCloud document

**Files:**

- Create: `apps/mobile/ios/Runner/PushRegistrationCoordinator.swift`
- Create: `apps/mobile/ios/Runner/Runner.entitlements`
- Create: `apps/mobile/ios/RunnerTests/PushRegistrationCoordinatorTests.swift`
- Modify: `apps/mobile/ios/Runner/AppDelegate.swift`
- Modify: `apps/mobile/ios/Runner.xcodeproj/project.pbxproj`

**Interfaces:**

- Produces: Method channel `kr.donminzzi.quotaconnector/push-registration`.
- Produces: Methods `getStatus` and `enable`.
- Produces: State keys `permission`, `apnsRegistration`, and `iCloudRegistration`.
- Produces: `PushRegistrationCoordinator.refreshRegistrationIfAuthorized()`.
- Consumes: AppDelegate APNs success and failure callbacks.

- [ ] **Step 1: Add the native test target and failing tests**

Create a `RunnerTests` unit-test target that hosts coordinator tests without launching the Flutter UI.
Inject notification-center, application-registration, environment, container-URL, and file-write collaborators.
Prove these exact behaviors:

```plaintext
authorized launch -> register with APNs
not determined launch -> no prompt and no registration
enable + granted -> register with APNs
enable + denied -> permission denied and no registration
token callback -> lowercase hexadecimal token
token callback -> schemaVersion 1 JSON
token callback -> environment from aps-environment
second token callback -> atomic replacement
missing iCloud container -> safe iCloud failure state
APNs failure -> safe APNs failure state
```

- [ ] **Step 2: Run the native test and verify failure**

Check machine load first:

```sh
uptime
```

Run only when the one-minute load is not above the core count:

```sh
cd apps/mobile/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Expected: FAIL because `PushRegistrationCoordinator` does not exist.

- [ ] **Step 3: Implement the coordinator**

Use these safe channel values:

```plaintext
permission: notDetermined | denied | authorized
apnsRegistration: notRegistered | pending | registered | failed
iCloudRegistration: notWritten | written | failed
```

Call `UNUserNotificationCenter.requestAuthorization(options: [.alert])` only from `enable`.
Call `UIApplication.registerForRemoteNotifications()` on the main queue after authorization.
Read the signed `aps-environment` entitlement through an injectable environment source.
Resolve `iCloud.kr.donminzzi.quotaconnector` through `FileManager.url(forUbiquityContainerIdentifier:)`.
Write `push-registration.json` with `Data.write(options: .atomic)`.
Return status values without error descriptions, paths, or tokens.

- [ ] **Step 4: Wire AppDelegate callbacks and the method channel**

Keep one coordinator instance on `AppDelegate`.
Create the method channel in `didInitializeImplicitFlutterEngine`.
Forward `didRegisterForRemoteNotificationsWithDeviceToken` to the coordinator.
Forward `didFailToRegisterForRemoteNotificationsWithError` without exposing the error text.
Call `refreshRegistrationIfAuthorized()` after engine initialization.

- [ ] **Step 5: Add capabilities to project configuration**

Add `Runner.entitlements` with these keys:

```xml
<key>aps-environment</key>
<string>$(APS_ENVIRONMENT)</string>
<key>com.apple.developer.icloud-container-identifiers</key>
<array>
  <string>iCloud.kr.donminzzi.quotaconnector</string>
</array>
<key>com.apple.developer.icloud-services</key>
<array>
  <string>CloudDocuments</string>
</array>
<key>com.apple.developer.ubiquity-container-identifiers</key>
<array>
  <string>iCloud.kr.donminzzi.quotaconnector</string>
</array>
```

Set `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` for the Runner build configurations.
Set `APS_ENVIRONMENT = development` for Debug and Profile.
Set `APS_ENVIRONMENT = production` for Release.
Add Push Notifications and iCloud capability declarations without changing the bundle identifier or team identifier.

- [ ] **Step 6: Run the native tests and verify pass**

Check machine load again, then run:

```sh
cd apps/mobile/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Expected: PASS without installing on the physical iPhone.

### Task 8: Add the Flutter outage-alert setup UI

**Files:**

- Create: `apps/mobile/lib/src/push_registration.dart`
- Create: `apps/mobile/lib/src/push_alerts_setup_card.dart`
- Modify: `apps/mobile/lib/main.dart`
- Modify: `apps/mobile/lib/src/quota_screen.dart`
- Test: `apps/mobile/test/push_registration_test.dart`
- Test: `apps/mobile/test/push_alerts_setup_card_test.dart`
- Modify: `apps/mobile/test/quota_screen_test.dart`

**Interfaces:**

- Consumes: Native method channel `kr.donminzzi.quotaconnector/push-registration`.
- Produces: `PushRegistrationClient.getStatus()` and `enable()`.
- Produces: `PushRegistrationState(permission, apnsRegistration, iCloudRegistration)`.
- Produces: `PushAlertsSetupCard(client)`.

- [ ] **Step 1: Write failing platform-client tests**

Mock the method channel.
Prove that `getStatus` and `enable` parse all approved values.
Prove that unknown or malformed values become a safe unavailable state.
Assert that thrown platform errors do not render native error text.

- [ ] **Step 2: Write failing widget tests**

Use a fake `PushRegistrationClient`.
Prove that the card renders:

```plaintext
Outage alerts
Notifications
APNs registration
iCloud registration
Enable outage alerts
```

Prove that the button calls `enable` once.
Prove that the three status rows update independently.
Prove that quota state rendering remains unchanged.

- [ ] **Step 3: Run focused Flutter tests and verify failure**

```sh
cd apps/mobile && flutter test test/push_registration_test.dart test/push_alerts_setup_card_test.dart test/quota_screen_test.dart
```

Expected: FAIL because the client and setup card do not exist.

- [ ] **Step 4: Implement the platform client and setup card**

Use one `MethodChannel` constant.
Keep the state model free of device tokens and error descriptions.
Load status when the card starts.
Disable the button while `enable` is pending.
Refresh all three status rows after the method completes.

- [ ] **Step 5: Inject the client without changing quota derivation**

Construct `MethodChannelPushRegistrationClient` in `main.dart`.
Pass it through `QuotaApp` to `QuotaScreen`.
Add the card as a separate section.
Do not move `_documentPath` to iCloud.
Keep `Quota Mobile` as the native display name.

- [ ] **Step 6: Run focused Flutter tests and verify pass**

```sh
cd apps/mobile && flutter test test/push_registration_test.dart test/push_alerts_setup_card_test.dart test/quota_screen_test.dart
```

Expected: PASS.

### Task 9: Document setup and run repository verification

**Files:**

- Modify: `README.md`
- Verify: All files from Tasks 1 through 8.

**Interfaces:**

- Consumes: The final command, registration contract, Keychain contract, and manual capability boundary.
- Produces: Operator setup and scheduling instructions.

- [ ] **Step 1: Update README with the bounded production flow**

Document this sequence:

```plaintext
capture provider status every five minutes
run monitor-provider-status after capture
read push-registration.json from the operator's iCloud Drive container
read APNs credentials from macOS Keychain
claim one provider transition
send one grouped APNs alert
```

Document the local `--registration-file` override.
Document at-most-once attempts and the lack of delivery guarantees.
Document that status-feed failures and local capture failures never trigger an outage alert.
Document that Apple capability activation, APNs key creation, Keychain import, LaunchAgent replacement, and physical-device installation remain manual approved operations.
Do not include credential values, device tokens, or absolute local paths.

- [ ] **Step 2: Format only the changed Dart files**

Run `dart format` with the explicit Connector and Flutter paths changed by this plan.
Do not run a bare repository-wide formatter.

- [ ] **Step 3: Run Connector analysis and serial tests**

```sh
cd apps/connector && dart analyze && dart test -j 1
```

Expected: analysis succeeds and all Connector tests pass.

- [ ] **Step 4: Run Flutter analysis and tests**

```sh
cd apps/mobile && flutter analyze && flutter test
```

Expected: analysis succeeds and all Flutter tests pass.

- [ ] **Step 5: Run native iOS tests as the only heavy job**

Run `uptime` first.
Do not start the test when the one-minute load is above the core count.

```sh
cd apps/mobile/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Expected: all native unit tests pass.

- [ ] **Step 6: Inspect privacy-sensitive output and SQLite fields**

Run the monitor against temporary fixture data with fake delivery.
Inspect only normalized SQLite columns and JSON keys.
Confirm that neither output contains a token, key, response body, rendered notification body, or local path.

- [ ] **Step 7: Run final Git checks**

```sh
git diff --check
git status --short
git diff --stat
git diff -- apps/connector apps/mobile README.md docs/specs docs/plans
```

Expected: only the approved implementation, tests, dependency lockfile, README, spec, and plan are present.

## Deferred Physical-Device Acceptance

Do not perform this section during normal implementation verification.
Request separate approval before each Apple Developer, Keychain, LaunchAgent, APNs, or physical-iPhone state change.

After approval:

1. Activate the Push Notifications and iCloud Documents capabilities for `kr.donminzzi.quotaconnector`.
2. Create the APNs signing key.
3. Import its approved values into the named Keychain items.
4. Announce the exact install command before writing to iPhone `00008140-001938282206801C`.
5. Install without using `flutter install`, because that command removes the existing app first.
6. Enable outage alerts in the app.
7. Confirm iCloud registration sync without displaying the token.
8. Announce and obtain approval before terminating the app on the daily phone.
9. Send one fixture-backed incident through APNs.
10. Confirm one lock-screen incident notification.
11. Send one fixture-backed recovery through APNs.
12. Confirm one lock-screen recovery notification.
13. Repeat both monitor checks and confirm that no new attempts occur.
14. Report which build remains installed on the daily phone.
