import Foundation
import Testing

@testable import SwarmbellApp

private func payload(
  _ tag: String, draft: Bool = false, prerelease: Bool = false,
  name: String = "Swarmbell-macOS-universal.zip", state: String = "uploaded", size: Int = 1024
) -> Data {
  Data(
    """
    {"tag_name":"\(tag)","draft":\(draft),"prerelease":\(prerelease),
      "assets":[{"name":"\(name)","state":"\(state)","size":\(size),"browser_download_url":"https://example.org/untrusted.zip"}]}
    """.utf8)
}

@Test func verifiesStableMacReleaseAndPinsLinksToSwarmbell() throws {
  let release = try MacVersion.published(in: payload("v0.10.0"))
  #expect(release > MacVersion("0.9.99")!)
  #expect(release < MacVersion("1.0.0")!)
  #expect(
    release.download.absoluteString
      == "https://github.com/andeplane/swarmbell/releases/download/v0.10.0/Swarmbell-macOS-universal.zip"
  )
  #expect(
    release.notes.absoluteString == "https://github.com/andeplane/swarmbell/releases/tag/v0.10.0")
}

@Test func refusesIncompleteDraftOrMalformedUpdates() {
  for data in [
    payload("v1.2.3", draft: true), payload("v1.2.3", prerelease: true),
    payload("v1.2.3", name: "other.zip"), payload("v1.2.3", state: "starter"),
    payload("v1.2.3", size: 0), Data("{}".utf8),
  ]
    + [
      "1.2.3", "v3", "v1.2.3-beta", "v01.2.3", "v2..3", "v2.3.-1", "v1.2.3/../other", "v1.2.3?x",
      "v2.0.0.0",
    ].map({ payload($0) })
  {
    #expect(throws: (any Error).self) { try MacVersion.published(in: data) }
  }
}

private struct Preferences {
  let name = UUID().uuidString
  var defaults: UserDefaults { UserDefaults(suiteName: name)! }
  func clear() { defaults.removePersistentDomain(forName: name) }
}

@MainActor
@Test func updateCheckPersistsUntilSkippedAndNewerReleasesStillAppear() async throws {
  let prefs = Preferences()
  defer { prefs.clear() }
  let current = SoftwareUpdates(version: "0.7.1", defaults: prefs.defaults) { MacVersion("0.8.0")! }
  defer { current.stop() }
  #expect(current.automatic)
  #expect(current.delay(at: Date()) == 0)
  await current.check()
  #expect(current.prompt?.string == "0.8.0")
  let checked = try #require(current.lastCheck)
  let restarted = SoftwareUpdates(version: "0.7.1", defaults: prefs.defaults) {
    MacVersion("0.9.0")!
  }
  defer { restarted.stop() }
  #expect(restarted.delay(at: checked.addingTimeInterval(600)) == 85800)
  #expect(restarted.delay(at: checked.addingTimeInterval(86500)) == 0)
  #expect(restarted.prompt?.string == "0.8.0")
  restarted.skip(MacVersion("0.8.0")!)
  #expect(restarted.prompt == nil)
  #expect(restarted.available?.string == "0.8.0")
  let skipped = SoftwareUpdates(version: "0.7.1", defaults: prefs.defaults)
  #expect(skipped.prompt == nil)
  await restarted.check()
  #expect(restarted.prompt?.string == "0.9.0")
  #expect(SoftwareUpdates(version: "0.9.0", defaults: prefs.defaults).available == nil)
}

@MainActor
@Test func disabledChecksStillAllowManualDownloadsAndFailuresPreserveKnownOffers() async {
  let prefs = Preferences()
  defer { prefs.clear() }
  let first = SoftwareUpdates(version: "0.7.1", defaults: prefs.defaults) { MacVersion("0.8.0")! }
  first.setAutomatic(false)
  await first.check()
  #expect(first.available != nil)
  #expect(first.prompt == nil)
  let second = SoftwareUpdates(version: "0.7.1", defaults: prefs.defaults) {
    throw URLError(.notConnectedToInternet)
  }
  defer { second.stop() }
  #expect(!second.automatic)
  second.setAutomatic(true)
  await second.check()
  #expect(second.failed)
  #expect(second.prompt?.string == "0.8.0")
  #expect(second.delay(at: Date()) <= 3600)
  #expect(second.delay(at: Date()) > 3500)
}

@MainActor
@Test func neverOffersSameOrOlderBuild() async {
  let prefs = Preferences()
  defer { prefs.clear() }
  for version in ["0.8.0", "0.10.0"] {
    let service = SoftwareUpdates(version: version, defaults: prefs.defaults) {
      MacVersion("0.8.0")!
    }
    await service.check()
    service.stop()
    #expect(!service.failed)
    #expect(service.available == nil)
  }
}
