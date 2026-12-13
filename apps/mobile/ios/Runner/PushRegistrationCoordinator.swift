import Flutter
import Foundation
import UIKit
import UserNotifications

final class PushRegistrationCoordinator {
  static let channelName = "quota_connector/push-registration"

  private let getAuthorizationStatus: (@escaping (UNAuthorizationStatus) -> Void) -> Void
  private let requestAuthorization: (UNAuthorizationOptions, @escaping (Bool) -> Void) -> Void
  private let registerForRemoteNotifications: () -> Void
  private let dispatchToMain: (@escaping () -> Void) -> Void
  private let signedEnvironment: () -> String?
  private let iCloudContainerURL: () -> URL?
  private let writeData: (Data, URL, Data.WritingOptions) throws -> Void
  private let now: () -> Date

  private var permission = "notDetermined"
  private var apnsRegistration = "notRegistered"
  private var iCloudRegistration = "notWritten"

  init(
    getAuthorizationStatus: @escaping (@escaping (UNAuthorizationStatus) -> Void) -> Void,
    requestAuthorization: @escaping (UNAuthorizationOptions, @escaping (Bool) -> Void) -> Void,
    registerForRemoteNotifications: @escaping () -> Void,
    dispatchToMain: @escaping (@escaping () -> Void) -> Void,
    signedEnvironment: @escaping () -> String?,
    iCloudContainerURL: @escaping () -> URL?,
    writeData: @escaping (Data, URL, Data.WritingOptions) throws -> Void,
    now: @escaping () -> Date
  ) {
    self.getAuthorizationStatus = getAuthorizationStatus
    self.requestAuthorization = requestAuthorization
    self.registerForRemoteNotifications = registerForRemoteNotifications
    self.dispatchToMain = dispatchToMain
    self.signedEnvironment = signedEnvironment
    self.iCloudContainerURL = iCloudContainerURL
    self.writeData = writeData
    self.now = now
  }

  static func production() -> PushRegistrationCoordinator {
    PushRegistrationCoordinator(
      getAuthorizationStatus: { completion in
        UNUserNotificationCenter.current().getNotificationSettings {
          completion($0.authorizationStatus)
        }
      },
      requestAuthorization: { options, completion in
        UNUserNotificationCenter.current().requestAuthorization(options: options) { granted, _ in
          completion(granted)
        }
      },
      registerForRemoteNotifications: {
        UIApplication.shared.registerForRemoteNotifications()
      },
      dispatchToMain: { action in
        if Thread.isMainThread {
          action()
        } else {
          DispatchQueue.main.async(execute: action)
        }
      },
      signedEnvironment: {
        #if APS_ENVIRONMENT_DEVELOPMENT
          return "development"
        #elseif APS_ENVIRONMENT_PRODUCTION
          return "production"
        #else
          return nil
        #endif
      },
      iCloudContainerURL: {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "QuotaICloudContainer") as? String,
          !identifier.isEmpty
        else { return nil }
        return FileManager.default.url(forUbiquityContainerIdentifier: identifier)
      },
      writeData: { data, url, options in
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try data.write(to: url, options: options)
      },
      now: Date.init
    )
  }

  func install(on channel: FlutterMethodChannel) {
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }

      switch call.method {
      case "getStatus":
        result(self.status())
      case "enable":
        self.enable { result($0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func status() -> [String: String] {
    [
      "permission": permission,
      "apnsRegistration": apnsRegistration,
      "iCloudRegistration": iCloudRegistration,
    ]
  }

  func refreshRegistrationIfAuthorized() {
    getAuthorizationStatus { [weak self] authorizationStatus in
      guard let self else { return }
      self.dispatchToMain {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
          self.permission = "authorized"
          self.startAPNsRegistration()
        case .denied:
          self.permission = "denied"
        case .notDetermined:
          self.permission = "notDetermined"
        @unknown default:
          self.permission = "notDetermined"
        }
      }
    }
  }

  func enable(completion: @escaping ([String: String]) -> Void) {
    requestAuthorization([.alert]) { [weak self] granted in
      guard let self else { return }
      self.dispatchToMain {
        if granted {
          self.permission = "authorized"
          self.startAPNsRegistration()
        } else {
          self.permission = "denied"
        }
        completion(self.status())
      }
    }
  }

  func didRegisterForRemoteNotifications(deviceToken: Data) {
    apnsRegistration = "registered"

    guard let environment = signedEnvironment(),
      environment == "development" || environment == "production",
      let containerURL = iCloudContainerURL()
    else {
      iCloudRegistration = "failed"
      return
    }

    let registrationURL = containerURL
      .appendingPathComponent("Documents", isDirectory: true)
      .appendingPathComponent("push-registration.json")
    let document: [String: Any] = [
      "schemaVersion": 1,
      "deviceToken": deviceToken.map { String(format: "%02x", $0) }.joined(),
      "environment": environment,
      "registeredAt": Self.timestamp(from: now()),
    ]

    do {
      let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
      try writeData(data, registrationURL, .atomic)
      iCloudRegistration = "written"
    } catch {
      iCloudRegistration = "failed"
    }
  }

  func didFailToRegisterForRemoteNotifications() {
    apnsRegistration = "failed"
  }

  private func startAPNsRegistration() {
    apnsRegistration = "pending"
    registerForRemoteNotifications()
  }

  private static func timestamp(from date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    return formatter.string(from: date)
  }
}
