import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private lazy var pushRegistrationCoordinator = PushRegistrationCoordinator.production()
  private var pushRegistrationChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: PushRegistrationCoordinator.channelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    pushRegistrationCoordinator.install(on: channel)
    pushRegistrationChannel = channel
    pushRegistrationCoordinator.refreshRegistrationIfAuthorized()
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    pushRegistrationCoordinator.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    pushRegistrationCoordinator.didFailToRegisterForRemoteNotifications()
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }
}
