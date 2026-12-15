import Combine
import Foundation

/// Only accept the stable three-component tags produced by release-macos.yml.
struct MacVersion: Comparable, Sendable {
  let string: String
  private let components: [UInt]

  init?(_ value: String) {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { UInt($0) }
    guard parts.count == 3, numbers.count == 3,
      numbers.map(String.init).joined(separator: ".") == value
    else { return nil }
    string = value
    components = numbers
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.components.lexicographicallyPrecedes(rhs.components)
  }

  // Never navigate to URLs supplied by the release response.
  var download: URL {
    URL(
      string: "https://github.com/andeplane/swarmbell/releases/download/v\(string)/\(Self.archive)")!
  }

  var notes: URL {
    URL(string: "https://github.com/andeplane/swarmbell/releases/tag/v\(string)")!
  }

  private static let archive = "Swarmbell-macOS-universal.zip"
  private struct Release: Decodable {
    struct Asset: Decodable {
      let name: String
      let state: String
      let size: Int
    }
    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
  }

  static func published(in data: Data) throws -> Self {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let release = try decoder.decode(Release.self, from: data)
    guard !release.draft, !release.prerelease, release.tagName.first == "v",
      let version = Self(String(release.tagName.dropFirst())),
      release.assets.contains(where: { $0.name == archive && $0.state == "uploaded" && $0.size > 0 }
      )
    else { throw URLError(.cannotParseResponse) }
    return version
  }

  static func latest() async throws -> Self {
    let url = URL(string: "https://api.github.com/repos/andeplane/swarmbell/releases/latest")!
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
    request.setValue("Swarmbell", forHTTPHeaderField: "User-Agent")
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url
    else { throw URLError(.badServerResponse) }
    return try published(in: data)
  }
}

/// Separate from agent collection. Only the Mac app starts this check.
@MainActor
final class SoftwareUpdates: ObservableObject {
  private enum Key {
    static let automatic = "updates.automatic"
    static let checked = "updates.lastSuccess"
    static let latest = "updates.latest"
    static let skipped = "updates.skipped"
    static let attempted = "updates.lastAttempt"
  }

  let installed: MacVersion?
  @Published private(set) var automatic: Bool
  @Published private(set) var checking = false
  @Published private(set) var failed = false
  @Published private(set) var lastCheck: Date?
  @Published private(set) var available: MacVersion?
  @Published private var skipped: String?

  private let defaults: UserDefaults
  private let fetch: @Sendable () async throws -> MacVersion
  private var scheduled: Task<Void, Never>?

  init(
    version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String,
    defaults: UserDefaults = .standard,
    fetch: @escaping @Sendable () async throws -> MacVersion = MacVersion.latest
  ) {
    self.defaults = defaults
    self.fetch = fetch
    installed = version.flatMap(MacVersion.init)
    automatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
    lastCheck = defaults.object(forKey: Key.checked) as? Date
    skipped = defaults.string(forKey: Key.skipped)
    if let installed, let cached = defaults.string(forKey: Key.latest).flatMap(MacVersion.init),
      cached > installed
    {
      available = cached
    }
  }

  var prompt: MacVersion? {
    guard automatic, let available, available.string != skipped else { return nil }
    return available
  }

  func skip(_ version: MacVersion) {
    skipped = version.string
    defaults.set(skipped, forKey: Key.skipped)
  }

  func setAutomatic(_ enabled: Bool) {
    automatic = enabled
    defaults.set(enabled, forKey: Key.automatic)
    schedule()
  }

  // Persist the cadence across restarts. Back off an hour after a network failure.
  func delay(at now: Date) -> TimeInterval {
    guard let attempt = defaults.object(forKey: Key.attempted) as? Date, attempt <= now
    else { return 0 }
    let interval: TimeInterval = lastCheck == attempt ? 86_400 : 3_600
    return max(0, interval - now.timeIntervalSince(attempt))
  }

  func stop() {
    scheduled?.cancel()
    scheduled = nil
  }

  func schedule() {
    stop()
    guard automatic, installed != nil else { return }
    let seconds = max(10, delay(at: Date()))
    scheduled = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.check()
    }
  }

  func check() async {
    guard let installed, !checking else { return }
    checking = true
    failed = false
    defer {
      checking = false
      if !Task.isCancelled { schedule() }
    }
    let now = Date()
    defaults.set(now, forKey: Key.attempted)
    do {
      let version = try await fetch()
      try Task.checkCancellation()
      defaults.set(version.string, forKey: Key.latest)
      defaults.set(now, forKey: Key.checked)
      lastCheck = now
      available = version > installed ? version : nil
    } catch {
      // A failed check cannot tell us that a known update went away.
      if !Task.isCancelled { failed = true }
    }
  }
}
