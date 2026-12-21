import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class Store: ObservableObject {
  @Published var state: QuotaState?
  @Published var message: String? = "사용량을 보려면 quota-state.json을 선택하세요."
  @Published var now = Date()
  @Published private(set) var labels =
    UserDefaults.standard.dictionary(forKey: "accountLabels") as? [String: String] ?? [:]

  func label(_ provider: Provider, as value: String?) {
    guard provider.accountKey != nil else { return }
    labels[provider.id] = value
    UserDefaults.standard.set(labels, forKey: "accountLabels")
  }

  private var refresh: Task<Void, Never>?

  deinit { refresh?.cancel() }

  init() {
    if let argument = CommandLine.arguments.dropFirst().first, argument.hasPrefix("/") {
      load(URL(fileURLWithPath: argument))
    }
  }

  func choose() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.begin { result in
      if result == .OK, let url = panel.url { self.load(url) }
    }
  }

  func load(_ url: URL, interval: Duration = .seconds(30)) {
    refresh?.cancel()
    state = nil
    message = "읽는 중…"
    refresh = Task { [weak self] in
      while !Task.isCancelled {
        let result = await Task.detached(priority: .utility) {
          try QuotaState.read(Data(contentsOf: url))
        }.result
        guard !Task.isCancelled, let self else { return }
        self.now = Date()
        switch result {
        case .success(let value):
          self.state = value
          self.message = self.providers.isEmpty ? "표시할 사용량이 없습니다." : nil
        case .failure(let error):
          self.state = nil
          if case QuotaState.Failure.version = error {
            self.message = "버전 2 사용량 파일을 선택하세요."
          } else {
            self.message = "파일을 읽을 수 없습니다. 경로와 형식을 확인하세요."
          }
        }
        try? await Task.sleep(for: interval)
      }
    }
  }

  private var supportedProviders: [Provider] {
    state?.providers.filter {
      $0.isAntigravity ? $0.accountKey == nil : ["claude", "codex"].contains($0.provider)
    } ?? []
  }

  var providers: [Provider] {
    let supported = supportedProviders
    let known = Set(supported.filter { $0.accountKey != nil }.map(\.provider))
    return supported.filter { $0.accountKey != nil || !known.contains($0.provider) }
  }

  var hiddenCaptureFailures: [Provider] {
    let visibleIDs = Set(providers.map(\.id))
    return supportedProviders.filter { $0.captureFailed && !visibleIDs.contains($0.id) }
  }

  var stale: Bool { state?.isStale(at: now) == true }
}

@main
enum QuotaBarEntry {
  @MainActor static func main() async {
    if let argument = CommandLine.arguments.dropFirst().first,
      let command = QuotaNotificationCommand(rawValue: argument)
    {
      exit(await command.run())
    }
    QuotaBar.main()
  }
}

struct QuotaBar: App {
  private static let notificationPresenter = QuotaNotificationPresenter()
  @StateObject private var store = Store()

  init() {
    NSApplication.shared.setActivationPolicy(.accessory)
    UNUserNotificationCenter.current().delegate = Self.notificationPresenter
  }

  var body: some Scene {
    MenuBarExtra {
      Panel(store: store)
    } label: {
      if let image = menuBarImage(
        store.providers,
        warning: store.stale || !store.hiddenCaptureFailures.isEmpty,
        labels: store.labels)
      {
        Image(nsImage: image)
          .accessibilityLabel(
            store.providers.map {
              let account = $0.isAntigravity ? "" : " \($0.accountLabel(store.labels))"
              return "\($0.name)\(account) 주간 잔여 \($0.percent)"
            }
              .joined(separator: ", "))
      } else {
        Text("Quota")
      }
    }
    .menuBarExtraStyle(.window)
  }
}

// MenuBarExtra can use the intrinsic SVG size and ignore SwiftUI frame modifiers.
@MainActor func menuBarImage(_ providers: [Provider], warning: Bool, labels: [String: String] = [:])
  -> NSImage?
{
  guard !providers.isEmpty else { return nil }
  let label = HStack(spacing: 8) {
    if warning || providers.contains(where: \.captureFailed) {
      Image(systemName: "exclamationmark.triangle.fill")
    }
    ForEach(providers, id: \.id) { provider in
      HStack(spacing: 3) {
        provider.logo
        if provider.accountKey != nil {
          Text(provider.accountLabel(labels))
        }
        Text(provider.percent)
      }
    }
  }
  .font(.system(size: 12, weight: .semibold))
  .foregroundStyle(.black)
  .fixedSize()
  .frame(height: 16)

  let renderer = ImageRenderer(content: label)
  renderer.scale = 2
  guard let bitmap = renderer.cgImage else { return nil }
  let size = NSSize(width: CGFloat(bitmap.width) / renderer.scale, height: 16)
  let image = NSImage(cgImage: bitmap, size: size)
  image.isTemplate = true
  return image
}

extension Provider {
  @MainActor var logo: some View {
    let resource = isAntigravity ? "gemini" : provider
    let url = Bundle.module.url(forResource: resource, withExtension: "svg", subdirectory: "Logos")
    let image = url.flatMap { NSImage(contentsOf: $0) } ?? NSImage(size: .zero)
    return Image(nsImage: image)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .frame(width: 16, height: 16)
      .accessibilityLabel(name)
  }

  func accountLabel(_ labels: [String: String]) -> String {
    guard let key = accountKey else { return "계정 미확인" }
    return labels[id] ?? String(key.prefix(4)).uppercased()
  }

  var percent: String { weeklyRemaining.map { "\(Int($0.rounded()))%" } ?? "—" }
}

// Reports the same height for every proposal and proposes that height to its content, so a
// ViewThatFits inside it can choose a ScrollView. A maxHeight frame would let MenuBarExtra size
// its window to the maximum and leave empty bands around shorter content.
struct CappedHeight: Layout {
  let maxHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, maxHeight))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

struct Panel: View {
  @ObservedObject var store: Store
  @State private var notificationTestFailed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("구독")
        Spacer()
        if store.stale { Text("10분 이상 갱신되지 않음").foregroundStyle(.orange) }
        if let date = store.state?.generatedAt {
          Text(date, format: .dateTime.month(.defaultDigits).day().hour().minute())
        }
      }
      .foregroundStyle(.white.opacity(0.8))
      if let message = store.message { Text(message) }
      ForEach(store.hiddenCaptureFailures, id: \.id) { provider in
        Text("\(provider.name) 수집 실패").foregroundStyle(.orange)
      }
      let rows = VStack(spacing: 16) {
        ForEach(store.providers, id: \.id) { provider in
          ProviderRow(provider: provider, store: store)
        }
      }
      CappedHeight(maxHeight: 320) {
        ViewThatFits(in: .vertical) {
          rows.fixedSize(horizontal: false, vertical: true)
          ScrollView { rows }
        }
      }
      Divider().overlay(.white.opacity(0.2))
      HStack {
        Button("파일 선택…", action: store.choose)
        Spacer()
        Button("리셋 알림 테스트") { Task { await testNotification() } }
        Spacer()
        Button("종료") { NSApp.terminate(nil) }
      }
      .buttonStyle(.plain)
    }
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(.white)
    .padding(18)
    .frame(width: 380)
    .fixedSize(horizontal: false, vertical: true)
    .background(Color(white: 0.36))
    .preferredColorScheme(.dark)
    .alert("알림을 보낼 수 없습니다", isPresented: $notificationTestFailed) {
      Button("확인", role: .cancel) {}
    } message: {
      Text("시스템 설정 › 알림에서 QuotaBar의 알림을 허용하세요.")
    }
  }

  private func testNotification() async {
    let center = UNUserNotificationCenter.current()
    do {
      guard try await center.requestAuthorization(options: [.alert]) else {
        notificationTestFailed = true
        return
      }
      try await QuotaNotification(
        title: "쿼타 리셋 알림 테스트", body: "QuotaBar의 macOS 알림이 켜져 있습니다."
      ).enqueue(in: center)
    } catch {
      notificationTestFailed = true
    }
  }
}

struct ProviderRow: View {
  let provider: Provider
  @ObservedObject var store: Store

  var body: some View {
    let remaining = provider.weeklyRemaining
    let windows = provider.detailWindows
    let tint = (remaining ?? 100) <= 10 ? Color(red: 237 / 255, green: 114 / 255, blue: 103 / 255) : Color.white
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        provider.logo
        Text(provider.name)
        if provider.accountKey != nil {
          Menu {
            Button("개인") { store.label(provider, as: "개인") }
            Button("업무") { store.label(provider, as: "업무") }
            Button("기본 이름") { store.label(provider, as: nil) }
          } label: {
            HStack(spacing: 4) {
              Text(provider.accountLabel(store.labels))
              Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .semibold))
                .accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.1), in: Capsule())
          }
          .buttonStyle(.plain)
          .menuIndicator(.hidden)
          .fixedSize()
        } else if !provider.isAntigravity {
          Text("계정 미확인").font(.caption).foregroundStyle(.white.opacity(0.75))
        }
        Spacer()
        Text("주간 잔여").font(.caption).foregroundStyle(.white.opacity(0.75))
        Text(provider.percent).font(.system(size: 16, weight: .bold)).foregroundStyle(tint)
      }
      .font(.system(size: 14, weight: .bold))
      if let remaining {
        GeometryReader { geometry in
          Capsule().fill(Color(white: 0.514))
            .overlay(alignment: .leading) {
              Capsule().fill(tint).frame(width: geometry.size.width * remaining / 100)
            }
        }.frame(height: 5)
      }
      if !windows.isEmpty {
        let details = windows.map { $0.detail(at: store.now) }
        ViewThatFits(in: .horizontal) {
          Text(details.joined(separator: "  |  ")).fixedSize()
          Text(details.joined(separator: "\n")).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white.opacity(0.86))
      }
      HStack {
        if provider.captureFailed { Text("수집 실패").foregroundStyle(.orange) }
        Text(windows.isEmpty ? "마지막 시도" : "마지막 수집")
        Text(provider.observedAt, format: .dateTime.month(.defaultDigits).day().hour().minute())
      }
      .font(.system(size: 10))
      .foregroundStyle(.white.opacity(0.75))
    }
  }
}
