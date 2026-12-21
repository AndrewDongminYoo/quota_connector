import SwiftUI
import Testing

@testable import QuotaBar

@MainActor @Test func panelLayout() throws {
  let store = Store()
  let state = try QuotaState.read(Data(sample.utf8))
  store.now = state.generatedAt
  store.state = state
  store.message = nil
  for mode in [ColorScheme.light, .dark] {
    let view = Panel(store: store).environment(\.colorScheme, mode)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 760)
    #expect(image.height < 800)
    if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
      let png = try #require(
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("Quota-\(mode).png"))
    }
  }
}

@MainActor @Test func readsAtomicReplacement() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data(sample.utf8).write(to: url, options: .atomic)
  defer { try? FileManager.default.removeItem(at: url) }
  let store = Store()
  store.load(url, interval: .milliseconds(30))
  for expected in [80.0, 95.0] {
    if expected == 95 {
      try Data(sample.replacing(":80,", with: ":95,").utf8).write(to: url, options: .atomic)
    }
    for _ in 0..<100 {
      if store.providers.first?.weeklyUsage == expected { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(store.providers.first?.weeklyUsage == expected)
  }
}

@MainActor @Test func windowOwnsCorners() throws {
  let renderer = ImageRenderer(content: Panel(store: Store()))
  let image = try #require(renderer.cgImage)
  let bitmap = NSBitmapImageRep(cgImage: image)
  let corner = try #require(bitmap.colorAt(x: 0, y: 0))
  #expect(corner.alphaComponent == 1)
}

@MainActor @Test func identifiedAccountMenuHasLightText() throws {
  let store = Store()
  let key = String(repeating: "a", count: 64)
  let json = """
    {"schemaVersion":2,"generatedAt":"2026-12-13T08:00:00Z","providers":[
      {"provider":"codex","accountKey":"\(key)","observedAt":"2026-12-13T08:00:00Z","windows":[]}
    ]}
    """
  let state = try QuotaState.read(Data(json.utf8))
  let provider = try #require(state.providers.first)
  let host = NSHostingView(
    rootView: ProviderRow(provider: provider, store: store)
      .frame(width: 344)
      .foregroundStyle(.white)
      .background(Color(white: 0.36))
      .environment(\.colorScheme, .light))
  let window = NSWindow(
    contentRect: NSRect(origin: .zero, size: host.fittingSize),
    styleMask: .borderless,
    backing: .buffered,
    defer: false)
  window.appearance = NSAppearance(named: .aqua)
  window.contentView = host
  window.displayIfNeeded()
  let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
  host.cacheDisplay(in: host.bounds, to: bitmap)
  if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("AccountMenu.png"))
  }
  let scale = Double(bitmap.pixelsWide) / host.bounds.width
  let label = Int(72 * scale)..<Int(128 * scale)
  let header = 0..<Int(18 * scale)
  let lightText = label.contains { x in
    header.contains { y in
      guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
      return color.redComponent > 0.65
    }
  }
  #expect(lightText)
}

@MainActor @Test func menuBarImageFitsBothProviders() throws {
  let providers = try QuotaState.read(Data(sample.utf8)).providers
  let image = try #require(menuBarImage(providers, warning: false))
  if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
    let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let png = try #require(
      NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("Menu.png"))
  }
  #expect(image.isTemplate)
  #expect(image.size.height == 16)
  #expect(image.size.width > 80)
  let single = try #require(menuBarImage([providers[0]], warning: false))
  #expect(image.size.width > single.size.width + 30)
}

@MainActor @Test func antigravityFitsInTheMenuBarAndPanel() throws {
  let store = Store()
  let json = sampleWithAntigravity(windows: [geminiFiveHour, geminiWeekly].joined(separator: ","))
  let state = try QuotaState.read(Data(json.utf8))
  store.now = state.generatedAt
  store.state = state
  store.message = nil
  let menu = try #require(menuBarImage(store.providers, warning: false))
  let existing = try #require(menuBarImage(Array(store.providers.dropFirst()), warning: false))
  #expect(menu.isTemplate)
  #expect(menu.size.height == 16)
  #expect((40...70).contains(menu.size.width - existing.size.width))
  let gemini = try #require(store.providers.first)
  let icon = try #require(ImageRenderer(content: gemini.logo.foregroundStyle(.black)).cgImage)
  let pixels = NSBitmapImageRep(cgImage: icon)
  let center = try #require(pixels.colorAt(x: 8, y: 8))
  #expect(center.alphaComponent > 0.9)

  let renderer = ImageRenderer(content: Panel(store: store))
  let panel = try #require(renderer.cgImage)
  #expect(panel.width == 380)
  #expect(panel.height <= 480)
  if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
    let bitmap = try #require(menu.cgImage(forProposedRect: nil, context: nil, hints: nil))
    for (name, image) in [("GeminiMenu", bitmap), ("GeminiPanel", panel)] {
      let png = try #require(
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
  }
}

@MainActor @Test func manyAccountsScrollInsideABoundedPanel() throws {
  let accounts = (0..<8).map { index in
    """
    {"provider":"codex","accountKey":"\(String(repeating: String(index), count: 64))",
     "observedAt":"2026-12-13T08:00:00Z","capture":{"status":"complete"},"windows":[
      {"key":"codex:secondary","windowDurationMins":10080,"usedPercent":29,"boundary":"unknown"}]}
    """
  }
  let json = """
    {"schemaVersion":2,"generatedAt":"2026-12-13T08:00:00Z","providers":[
      {"provider":"codex","observedAt":"2026-12-13T07:00:00Z","windows":[]}],
     "otherAccounts":[\(accounts.joined(separator: ","))]}
    """
  let store = Store()
  let state = try QuotaState.read(Data(json.utf8))
  store.now = state.generatedAt
  store.state = state
  store.message = nil
  try #require(store.providers.count == 8)

  let host = hostedPanel(store)
  let scrollViews = host.descendants(of: NSScrollView.self)
  let scrollView = try #require(scrollViews.first)
  #expect(scrollViews.count == 1)
  #expect(abs(scrollView.frame.height - 320) < 1)
  #expect((scrollView.documentView?.frame.height ?? 0) > scrollView.frame.height)
  #expect(host.bounds.height < 480)
  if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("ManyAccountsPanel.png"))
  }
}

@MainActor @Test func fewAccountsDoNotScroll() throws {
  let store = Store()
  let state = try QuotaState.read(Data(sample.utf8))
  store.now = state.generatedAt
  store.state = state
  store.message = nil
  let host = hostedPanel(store)
  #expect(host.descendants(of: NSScrollView.self).isEmpty)
}

@MainActor private func hostedPanel(_ store: Store) -> NSView {
  let host = NSHostingView(rootView: Panel(store: store))
  let window = NSWindow(
    contentRect: NSRect(origin: .zero, size: host.fittingSize),
    styleMask: .borderless,
    backing: .buffered,
    defer: false)
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  window.displayIfNeeded()
  return host
}

extension NSView {
  fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
    subviews.flatMap { view -> [T] in
      if let match = view as? T { return [match] }
      return view.descendants(of: type)
    }
  }
}

@MainActor @Test func accountsAreDistinctAndUnassignedHistoryIsNotDoubleCounted() throws {
  let store = Store()
  let key = String(repeating: "a", count: 64)
  let other = String(repeating: "b", count: 64)
  let json = """
    {"schemaVersion":2,"generatedAt":"2026-12-13T08:00:00Z","providers":[
      {"provider":"codex","observedAt":"2026-12-13T07:00:00Z","windows":[]}],"otherAccounts":[
      {"provider":"codex","accountKey":"\(key)","observedAt":"2026-12-13T07:30:00Z","windows":[]},
      {"provider":"codex","accountKey":"\(other)","observedAt":"2026-12-13T08:00:00Z","windows":[]}
    ]}
    """
  store.state = try QuotaState.read(Data(json.utf8))
  #expect(store.state?.providers.count == 3)
  #expect(store.providers.map(\.accountKey) == [key, other])
  #expect(store.providers.map { $0.accountLabel([:]) } == ["AAAA", "BBBB"])
  let labels = ["codex/" + key: "개인", "codex/" + other: "업무"]
  #expect(store.providers.map { $0.accountLabel(labels) } == ["개인", "업무"])
  #expect(throws: (any Error).self) {
    try QuotaState.read(Data(json.replacing(other, with: key).utf8))
  }
}

@MainActor @Test func hiddenCodexHistoryDoesNotHideCaptureFailure() throws {
  let store = Store()
  let key = String(repeating: "a", count: 64)
  let json = """
    {"schemaVersion":2,"generatedAt":"2026-12-13T08:00:00Z","providers":[
      {"provider":"codex","observedAt":"2026-12-13T08:00:00Z","windows":[],
       "capture":{"status":"complete"}}],"otherAccounts":[
      {"provider":"codex","accountKey":"\(key)","observedAt":"2026-12-13T07:30:00Z","windows":[]}
    ]}
    """
  let state = try QuotaState.read(Data(json.utf8))
  store.now = state.generatedAt
  store.state = state
  store.message = nil
  let healthy = try #require(ImageRenderer(content: Panel(store: store)).cgImage)

  store.state = try QuotaState.read(Data(json.replacing("complete", with: "failed").utf8))
  #expect(store.providers.map(\.accountKey) == [key])
  #expect(store.hiddenCaptureFailures.map(\.provider) == ["codex"])
  let failed = try #require(ImageRenderer(content: Panel(store: store)).cgImage)
  #expect(failed.height > healthy.height)
  if let directory = ProcessInfo.processInfo.environment["QUOTA_PREVIEW"] {
    let png = try #require(
      NSBitmapImageRep(cgImage: failed).representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("CodexFailurePanel.png"))
  }
}
