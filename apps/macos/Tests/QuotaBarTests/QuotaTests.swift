import Foundation
import Testing

@testable import QuotaBar

let sample = """
  {
    "schemaVersion": 2, "generatedAt": "2026-12-13T08:00:00.000Z",
    "providers": [
      {"provider":"claude","observedAt":"2026-12-13T07:59:00.000Z","windows":[
        {"key":"fiveHour","usedPercent":100,"boundary":"fixed","resetsAt":"2026-12-13T09:00:00.000Z"},
        {"key":"sevenDay","usedPercent":80,"boundary":"fixed","resetsAt":"2026-12-18T09:00:00.000Z"}
      ]},
      {"provider":"codex","observedAt":"2026-12-13T08:00:00.000Z","capture":{"status":"complete"},"windows":[
        {"key":"codex:primary","windowDurationMins":300,"usedPercent":100,"boundary":"sliding","resetsAt":"2026-12-14T09:00:00.000Z"},
        {"key":"codex:secondary","windowDurationMins":10080,"usedPercent":29,"boundary":"unknown"}
      ]}
    ]
  }
  """

@Test func summary() throws {
  let state = try QuotaState.read(Data(sample.utf8))
  #expect(state.providers.map(\.weeklyUsage) == [80, 29])
  #expect(state.providers[0].windows[0].deadline != nil)
  #expect(state.providers[1].windows[0].deadline == nil)
  #expect(state.isStale(at: state.generatedAt.addingTimeInterval(601)))
  #expect(!state.isStale(at: state.generatedAt))
}

@Test func invalidExport() {
  for invalid in [
    sample.replacing("Version\": 2", with: "Version\": 1"),
    sample.replacing(":100,", with: ":160,"), "{}",
  ] {
    #expect(throws: (any Error).self) { try QuotaState.read(Data(invalid.utf8)) }
  }
}

@Test func emptyCapture() throws {
  let json = """
    {"schemaVersion":2,"generatedAt":"2026-12-13T08:00:00Z","providers":[
      {"provider":"codex","observedAt":"2026-12-13T08:00:00Z","capture":{"status":"failed"},"windows":[]}
    ]}
    """
  let provider = try #require(QuotaState.read(Data(json.utf8)).providers.first)
  #expect(provider.weeklyUsage == nil)
  #expect(provider.captureFailed)
}

@Test func neverSubstituteShortWindow() throws {
  let shortOnly = sample.replacing("sevenDay", with: "other")
    .replacing("10080", with: "300")
  let state = try QuotaState.read(Data(shortOnly.utf8))
  #expect(state.providers.map(\.percent) == ["—", "—"])
}

@Test func weeklyCodexCanBePrimary() throws {
  let weeklyFirst = sample.replacing("codex:primary", with: "temporary")
    .replacing("codex:secondary", with: "codex:primary")
    .replacing("temporary", with: "codex:secondary")
  let state = try QuotaState.read(Data(weeklyFirst.utf8))
  #expect(state.providers.last?.weeklyUsage == 29)
}

@Test func weeklyBalance() throws {
  let state = try QuotaState.read(Data(sample.utf8))
  #expect(state.providers.map(\.percent) == ["20%", "71%"])
  for (used, expected) in [(0, "100%"), (90, "10%"), (100, "0%")] {
    let json = sample.replacing(":80,", with: ":\(used),")
    let provider = try #require(QuotaState.read(Data(json.utf8)).providers.first)
    #expect(provider.percent == expected)
    #expect(provider.windows[1].detail(at: state.generatedAt).contains(expected + " 남음"))
  }
}

@Test func overLimitDoesNotHideOtherAccounts() throws {
  let data = sample.replacing(":29,", with: ":101,")
  let state = try QuotaState.read(Data(data.utf8))
  #expect(state.providers.map(\.percent) == ["20%", "0%"])
  #expect(state.providers[1].windows[1].detail(at: state.generatedAt).contains("0% 남음"))
}

@Test func mainWeeklyWindowTakesPriorityOverFallback() throws {
  let data = sample.replacing(
    "{\"key\":\"codex:secondary\"",
    with: """
      {"key":"@fallback:secondary","windowDurationMins":10080,"usedPercent":95,"boundary":"unknown"},
      {"key":"codex:secondary"
      """)
  let state = try QuotaState.read(Data(data.utf8))
  #expect(state.providers.last?.percent == "71%")
}

func sampleWithAntigravity(windows: String) -> String {
  sample.replacing(
    #""providers": ["#,
    with: """
      "providers": [
        {"provider":"antigravity","source":"agy","observedAt":"2026-12-13T08:00:00Z",
         "windows":[\(windows)]},
      """)
}

let geminiFiveHour = """
  {"key":"gemini:fiveHour","windowDurationMins":300,"usedPercent":100,
   "boundary":"unknown","resetsAt":"2026-12-13T09:00:00Z"}
  """
let geminiWeekly = """
  {"key":"gemini:sevenDay","windowDurationMins":10080,"usedPercent":23,
   "boundary":"fixed","resetsAt":"2026-12-18T09:00:00Z"}
  """
private let unrelatedWeekly = """
  {"key":"claude_gpt:sevenDay","windowDurationMins":10080,"usedPercent":65,"boundary":"unknown"}
  """

@MainActor @Test func antigravityShowsOnlyGeminiWeeklyAndFiveHourWindows() throws {
  let windows = [unrelatedWeekly, geminiFiveHour, geminiWeekly].joined(separator: ",")
  let json = sampleWithAntigravity(windows: windows)
  let store = Store()
  let state = try QuotaState.read(Data(json.utf8))
  store.state = state

  #expect(store.menuProviders.map(\.name) == ["Antigravity", "Claude", "Codex"])
  let entry = try #require(store.providers.first)
  #expect(entry.percent == "77%")
  #expect(entry.detailWindows.map(\.label) == ["Gemini 5시간", "Gemini 주간"])
  #expect(entry.detailWindows.map { $0.deadline != nil } == [false, true])
  #expect(entry.detailWindows[0].detail(at: state.generatedAt) == "Gemini 5시간 0% 남음 · 리셋 미정")
}

@MainActor @Test func antigravityNeverSubstitutesAnotherWindowForWeeklyBalance() throws {
  for windows in ["", [geminiFiveHour, unrelatedWeekly].joined(separator: ",")] {
    let store = Store()
    store.state = try QuotaState.read(Data(sampleWithAntigravity(windows: windows).utf8))
    #expect(store.menuProviders.filter { $0.provider == "antigravity" }.map(\.percent) == ["—"])
  }
}
