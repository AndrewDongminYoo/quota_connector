import UserNotifications
import XCTest

@testable import Runner

final class PushRegistrationCoordinatorTests: XCTestCase {
  func testAuthorizedLaunchRegistersWithAPNsWithoutPrompting() {
    let dependencies = Dependencies()
    dependencies.authorizationStatus = .authorized
    let coordinator = dependencies.makeCoordinator()

    coordinator.refreshRegistrationIfAuthorized()

    XCTAssertEqual(dependencies.authorizationRequestCount, 0)
    XCTAssertEqual(dependencies.registrationCount, 1)
    XCTAssertEqual(
      coordinator.status(),
      safeStatus(permission: "authorized", apns: "pending", iCloud: "notWritten")
    )
  }

  func testNotDeterminedLaunchDoesNotPromptOrRegisterWithAPNs() {
    let dependencies = Dependencies()
    dependencies.authorizationStatus = .notDetermined
    let coordinator = dependencies.makeCoordinator()

    coordinator.refreshRegistrationIfAuthorized()

    XCTAssertEqual(dependencies.authorizationRequestCount, 0)
    XCTAssertEqual(dependencies.registrationCount, 0)
    XCTAssertEqual(
      coordinator.status(),
      safeStatus(permission: "notDetermined", apns: "notRegistered", iCloud: "notWritten")
    )
  }

  func testEnableGrantedRequestsAlertAuthorizationAndRegistersWithAPNs() {
    let dependencies = Dependencies()
    dependencies.authorizationGranted = true
    let coordinator = dependencies.makeCoordinator()
    var returnedStatus: [String: String]?

    coordinator.enable { returnedStatus = $0 }

    XCTAssertEqual(dependencies.authorizationRequestCount, 1)
    XCTAssertEqual(dependencies.requestedOptions, [.alert])
    XCTAssertEqual(dependencies.registrationCount, 1)
    XCTAssertEqual(
      returnedStatus,
      safeStatus(permission: "authorized", apns: "pending", iCloud: "notWritten")
    )
  }

  func testEnableDeniedReturnsDeniedWithoutRegisteringWithAPNs() {
    let dependencies = Dependencies()
    dependencies.authorizationGranted = false
    let coordinator = dependencies.makeCoordinator()
    var returnedStatus: [String: String]?

    coordinator.enable { returnedStatus = $0 }

    XCTAssertEqual(dependencies.registrationCount, 0)
    XCTAssertEqual(
      returnedStatus,
      safeStatus(permission: "denied", apns: "notRegistered", iCloud: "notWritten")
    )
  }

  func testTokenCallbackWritesLowercaseHexadecimalWithoutReturningToken() throws {
    let dependencies = Dependencies()
    let coordinator = dependencies.makeCoordinator()

    coordinator.didRegisterForRemoteNotifications(deviceToken: Data([0x00, 0x0A, 0x7F, 0xFF]))

    let document = try XCTUnwrap(dependencies.lastDocument)
    XCTAssertEqual(document["deviceToken"] as? String, "000a7fff")
    assertSafe(coordinator.status(), excluding: ["000a7fff"])
  }

  func testTokenCallbackWritesExactSchemaOneDocument() throws {
    let dependencies = Dependencies()
    let coordinator = dependencies.makeCoordinator()

    coordinator.didRegisterForRemoteNotifications(deviceToken: Data([0x01, 0x23]))

    let document = try XCTUnwrap(dependencies.lastDocument)
    XCTAssertEqual(Set(document.keys), ["schemaVersion", "deviceToken", "environment", "registeredAt"])
    XCTAssertEqual(document["schemaVersion"] as? Int, 1)
    XCTAssertEqual(document["deviceToken"] as? String, "0123")
    XCTAssertEqual(document["environment"] as? String, "development")
    XCTAssertEqual(document["registeredAt"] as? String, "2026-09-04T00:00:00.123Z")
    XCTAssertEqual(dependencies.lastWriteOptions, .atomic)
  }

  func testTokenCallbackUsesOnlyValidSignedEnvironment() throws {
    let productionDependencies = Dependencies()
    productionDependencies.environment = "production"
    let productionCoordinator = productionDependencies.makeCoordinator()

    productionCoordinator.didRegisterForRemoteNotifications(deviceToken: Data([0xAB]))

    XCTAssertEqual(try XCTUnwrap(productionDependencies.lastDocument)["environment"] as? String, "production")

    let invalidDependencies = Dependencies()
    invalidDependencies.environment = "entitlement-secret"
    let invalidCoordinator = invalidDependencies.makeCoordinator()

    invalidCoordinator.didRegisterForRemoteNotifications(deviceToken: Data([0xCD]))

    XCTAssertEqual(
      invalidCoordinator.status(),
      safeStatus(permission: "notDetermined", apns: "registered", iCloud: "failed")
    )
    XCTAssertEqual(invalidDependencies.writeCount, 0)
    assertSafe(invalidCoordinator.status(), excluding: ["entitlement-secret", "cd"])
  }

  func testSecondTokenAtomicallyReplacesRegistrationAtSameURL() throws {
    let dependencies = Dependencies()
    let coordinator = dependencies.makeCoordinator()

    coordinator.didRegisterForRemoteNotifications(deviceToken: Data([0x01]))
    coordinator.didRegisterForRemoteNotifications(deviceToken: Data([0x02]))

    XCTAssertEqual(dependencies.writeCount, 2)
    XCTAssertEqual(Set(dependencies.writtenURLs).count, 1)
    XCTAssertEqual(dependencies.writtenOptions, [.atomic, .atomic])
    XCTAssertEqual(try XCTUnwrap(dependencies.lastDocument)["deviceToken"] as? String, "02")
  }

  func testMissingICloudContainerKeepsAPNsRegisteredAndReturnsSafeStorageFailure() {
    let dependencies = Dependencies()
    dependencies.containerURL = nil
    let coordinator = dependencies.makeCoordinator()

    coordinator.didRegisterForRemoteNotifications(deviceToken: Data([0xDE, 0xAD]))

    XCTAssertEqual(
      coordinator.status(),
      safeStatus(permission: "notDetermined", apns: "registered", iCloud: "failed")
    )
    XCTAssertEqual(dependencies.writeCount, 0)
    assertSafe(coordinator.status(), excluding: ["dead", dependencies.fixtureContainer.path])
  }

  func testAPNsFailureReturnsSafeFailureWithoutChangingICloudState() {
    let dependencies = Dependencies()
    let coordinator = dependencies.makeCoordinator()

    coordinator.didFailToRegisterForRemoteNotifications()

    XCTAssertEqual(
      coordinator.status(),
      safeStatus(permission: "notDetermined", apns: "failed", iCloud: "notWritten")
    )
    assertSafe(coordinator.status(), excluding: ["native APNs error", dependencies.fixtureContainer.path])
  }

  private func safeStatus(permission: String, apns: String, iCloud: String) -> [String: String] {
    [
      "permission": permission,
      "apnsRegistration": apns,
      "iCloudRegistration": iCloud,
    ]
  }

  private func assertSafe(
    _ status: [String: String],
    excluding sensitiveValues: [String],
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(
      Set(status.keys),
      ["permission", "apnsRegistration", "iCloudRegistration"],
      file: file,
      line: line
    )
    let renderedStatus = String(describing: status)
    for sensitiveValue in sensitiveValues {
      XCTAssertFalse(renderedStatus.contains(sensitiveValue), file: file, line: line)
    }
  }
}

private final class Dependencies {
  let fixtureContainer = URL(
    fileURLWithPath: "/private/fixture/iCloud.kr.donminzzi.quotaconnector"
  )
  var authorizationStatus: UNAuthorizationStatus = .notDetermined
  var authorizationGranted = false
  var authorizationRequestCount = 0
  var requestedOptions: UNAuthorizationOptions = []
  var registrationCount = 0
  var environment: String? = "development"
  var containerURL: URL?
  var writeError: Error?
  var writtenData: [Data] = []
  var writtenURLs: [URL] = []
  var writtenOptions: [Data.WritingOptions] = []

  init() {
    containerURL = fixtureContainer
  }

  var writeCount: Int { writtenData.count }
  var lastWriteOptions: Data.WritingOptions? { writtenOptions.last }
  var lastDocument: [String: Any]? {
    guard let data = writtenData.last else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  func makeCoordinator() -> PushRegistrationCoordinator {
    PushRegistrationCoordinator(
      getAuthorizationStatus: { completion in completion(self.authorizationStatus) },
      requestAuthorization: { options, completion in
        self.authorizationRequestCount += 1
        self.requestedOptions = options
        completion(self.authorizationGranted)
      },
      registerForRemoteNotifications: { self.registrationCount += 1 },
      dispatchToMain: { action in action() },
      signedEnvironment: { self.environment },
      iCloudContainerURL: { self.containerURL },
      writeData: { data, url, options in
        if let writeError = self.writeError { throw writeError }
        self.writtenData.append(data)
        self.writtenURLs.append(url)
        self.writtenOptions.append(options)
      },
      now: { Date(timeIntervalSince1970: 1_788_480_000.123) }
    )
  }
}
