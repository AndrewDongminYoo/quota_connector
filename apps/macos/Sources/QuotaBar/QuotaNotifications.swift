import Foundation
import UserNotifications

struct QuotaNotification: Decodable {
  let title: String
  let body: String

  init(title: String, body: String) {
    self.title = title
    self.body = body
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let title = try values.decode(String.self, forKey: .title)
    let body = try values.decode(String.self, forKey: .body)
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw DecodingError.dataCorrupted(.init(
        codingPath: decoder.codingPath, debugDescription: "Notification title and body are required."))
    }
    self.init(title: title, body: body)
  }

  private enum CodingKeys: CodingKey { case title, body }

  func enqueue(in center: UNUserNotificationCenter) async throws {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    try await center.add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
  }
}

final class QuotaNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list]
  }
}

enum QuotaNotificationCommand: String {
  case status = "--notification-status"
  case deliver = "--deliver-notification"

  func run() async -> Int32 {
    let notification: QuotaNotification?
    switch self {
    case .status:
      notification = nil
    case .deliver:
      do {
        notification = try JSONDecoder().decode(
          QuotaNotification.self, from: FileHandle.standardInput.readDataToEndOfFile())
      } catch {
        return 64
      }
    }

    guard Bundle.main.bundleURL.pathExtension == "app" else { return 78 }
    let center = UNUserNotificationCenter.current()
    guard await center.notificationSettings().authorizationStatus == .authorized else { return 77 }
    do {
      try await notification?.enqueue(in: center)
      return 0
    } catch {
      return 1
    }
  }
}
