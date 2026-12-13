import Foundation

struct QuotaState: Decodable, Sendable {
  let schemaVersion: Int
  let generatedAt: Date
  let providers: [Provider]

  private enum CodingKeys: CodingKey { case schemaVersion, generatedAt, providers, otherAccounts }

  init(from decoder: Decoder) throws {
    let document = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try document.decode(Int.self, forKey: .schemaVersion)
    generatedAt = try document.decode(Date.self, forKey: .generatedAt)
    providers = try document.decode([Provider].self, forKey: .providers)
      + (document.decodeIfPresent([Provider].self, forKey: .otherAccounts) ?? [])
  }

  enum Failure: Error { case version, invalid }

  static func read(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let value = try decoder.singleValueContainer().decode(String.self)
      return try Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(
        value)
    }
    let state = try decoder.decode(Self.self, from: data)
    guard state.schemaVersion == 2 else { throw Failure.version }
    guard
      Set(state.providers.map(\.id)).count == state.providers.count,
      state.providers.allSatisfy({ provider in
        if let key = provider.accountKey,
          key.count != 64 || !key.allSatisfy({ $0.isHexDigit })
        {
          return false
        }
        return provider.provider == "codex"
          || provider.windows.allSatisfy { (0...100).contains($0.usedPercent) }
      })
    else { throw Failure.invalid }
    return state
  }

  func isStale(at now: Date) -> Bool {
    now.timeIntervalSince(generatedAt) > 600
  }
}

struct Provider: Decodable, Sendable {
  struct Capture: Decodable { let status: String }
  let provider: String
  let observedAt: Date
  let capture: Capture?
  let windows: [QuotaWindow]

  let accountKey: String?
  var id: String { provider + "/" + (accountKey ?? "unknown") }
  var isAntigravity: Bool { provider == "antigravity" }
  var detailWindows: [QuotaWindow] {
    guard isAntigravity else { return windows }
    return windows.filter { $0.key == "gemini:fiveHour" || $0.key == "gemini:sevenDay" }
  }
  private var weeklyWindow: QuotaWindow? {
    if provider == "claude" { return windows.first { $0.key == "sevenDay" } }
    if isAntigravity { return windows.first { $0.key == "gemini:sevenDay" } }
    let weekly = windows.filter { $0.windowDurationMins == 10080 }
    return weekly.first { $0.key.hasPrefix("codex:") }
      ?? weekly.first { $0.key.hasPrefix("@fallback:") }
  }
  var weeklyUsage: Double? { weeklyWindow?.usedPercent }
  var weeklyRemaining: Double? { weeklyWindow?.remaining }
  var captureFailed: Bool { capture.map { $0.status != "complete" } ?? false }
  var name: String {
    switch provider {
    case "antigravity": "Antigravity"
    case "claude": "Claude"
    default: "Codex"
    }
  }
}

struct QuotaWindow: Decodable, Sendable {
  enum Boundary: String, Decodable { case fixed, sliding, unknown }
  let key: String
  let usedPercent: Double
  let windowDurationMins: Int?
  let boundary: Boundary
  let resetsAt: Date?

  var remaining: Double { min(100, max(0, 100 - usedPercent)) }
  var deadline: Date? { boundary == .fixed ? resetsAt : nil }

  var label: String {
    if key.hasPrefix("codex:") || key.hasPrefix("@fallback:") {
      if windowDurationMins == 10080 { return "주간" }
      if windowDurationMins == 300 { return "5시간" }
    }
    return switch key {
    case "fiveHour": "5시간"
    case "sevenDay": "주간"
    case "codex:primary": "기본"
    case "codex:secondary": "보조"
    case "gemini:fiveHour": "Gemini 5시간"
    case "gemini:sevenDay": "Gemini 주간"
    default: key
    }
  }

  func detail(at now: Date) -> String {
    let balance = "\(label) \(Int(remaining.rounded()))% 남음"
    guard let deadline else {
      return balance + (boundary == .sliding ? " · 이동 구간" : " · 리셋 미정")
    }
    guard deadline > now else { return balance + " · 갱신 대기" }
    let calendar = Calendar.current
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: now),
        to: calendar.startOfDay(for: deadline)
      ).day ?? 0
    let format = DateFormatter()
    format.dateFormat = days == 0 ? "HH:mm" : "M/d"
    let suffix = days == 0 ? "" : days == 1 ? " · 내일" : " · \(days)일 후"
    return balance + " · " + format.string(from: deadline) + " 리셋" + suffix
  }
}
