import Foundation
import Testing

@testable import QuotaBar

@Test func notificationPayloadPreservesText() throws {
  let payload = Data(#"{"title":"쿼타 리셋","body":"Gemini\n\"weekly\""}"#.utf8)
  let message = try JSONDecoder().decode(QuotaNotification.self, from: payload)
  #expect(message.title == "쿼타 리셋")
  #expect(message.body == "Gemini\n\"weekly\"")
}

@Test func notificationPayloadRequiresBothTextFields() {
  for payload in [#"{"title":"Reset"}"#, #"{"title":"Reset","body":" \n"}"#] {
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(QuotaNotification.self, from: Data(payload.utf8))
    }
  }
}
