import Foundation
import Testing

@testable import SwarmbellCore

private struct HookFixture {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var helper: URL { home.appendingPathComponent("Helper's directory/swarmbell") }
  var directory: URL { home.appendingPathComponent("Hook events") }
  var marker: URL { directory.appendingPathComponent(".observer-ready") }

  init() throws {
    try FileManager.default.createDirectory(
      at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  }

  func remove() { try? FileManager.default.removeItem(at: home) }

  func configure(_ harness: Harness, install: Bool = true) throws -> CursorInstallationResult {
    try HarnessHookInstaller.configure(
      harness, install: install, executableURL: helper, home: home, eventDirectory: directory)
  }

  @discardableResult
  func write(_ path: String, _ contents: String) throws -> URL {
    let file = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contents.utf8).write(to: file)
    return file
  }
}

@Test(arguments: [Harness.gemini, .copilot, .droid, .windsurf])
func installationUsesNativeFormatAndUninstallsOnlyOurCommands(_ harness: Harness) throws {
  let fixture = try HookFixture()
  defer { fixture.remove() }
  let result = try fixture.configure(harness)
  let data = try Data(contentsOf: result.configurationURL)
  let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  let source: Any = harness == .droid ? root : (root["hooks"] ?? [String: Any]())
  let hooks = try #require(source as? [String: [[String: Any]]])
  let events = HarnessHookEvent.events(for: harness)
  #expect(result.changed)
  #expect(result.backupURL == nil)
  #expect(result.installedHookCount == events.count)
  #expect(Set(hooks.keys) == Set(events))
  #expect(FileManager.default.fileExists(atPath: fixture.marker.path))
  for event in events {
    let entry = try #require(hooks[event]?.first)
    let command: String
    switch harness {
    case .copilot:
      #expect(root["version"] as? Int == 1)
      command = try #require(entry["bash"] as? String)
    case .windsurf:
      #expect(entry["show_output"] as? Bool == false)
      command = try #require(entry["command"] as? String)
    default:
      let inner = try #require((entry["hooks"] as? [[String: String]])?.first)
      #expect(inner["type"] == "command")
      command = try #require(inner["command"])
    }
    #expect(command.contains("Helper'\\''s directory/swarmbell'"))
    #expect(command.contains(" --observe-hook \(harness.rawValue) --hook-event \(event) "))
    #expect(command.hasSuffix("--event-directory '\(fixture.directory.path)' --swarmbell-observer"))
  }
  let repeatInstall = try fixture.configure(harness)
  #expect(!repeatInstall.changed)
  #expect(try Data(contentsOf: result.configurationURL) == data)
  let observed = try fixture.write("Hook events/example.json", "{}")
  let removed = try fixture.configure(harness, install: false)
  #expect(removed.changed)
  #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
  #expect(FileManager.default.fileExists(atPath: observed.path))
  let updated = try String(contentsOf: result.configurationURL, encoding: .utf8)
  #expect(!updated.contains("--swarmbell-observer"))
  let again = try fixture.configure(harness, install: false)
  #expect(!again.changed)
}

@Test func geminiHookSetupPreservesForeignCommandsSettingsAndPermissions() throws {
  let fixture = try HookFixture()
  defer { fixture.remove() }
  let original = """
    {"model":{"name":"chosen"},"hooks":{"BeforeAgent":[
      {"matcher":"*","hooks":[{"command":"existing","type":"command","extra":true}]}
    ],"FutureEvent":[{"custom":true}]}}
    """
  let file = try fixture.write(".gemini/settings.json", original)
  try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
  let result = try fixture.configure(.gemini)
  let backup = try #require(result.backupURL)
  #expect(try Data(contentsOf: backup) == Data(original.utf8))
  let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
  #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o640)
  _ = try fixture.configure(.gemini, install: false)
  let after = try #require(
    JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
  let before = try #require(
    JSONSerialization.jsonObject(with: Data(original.utf8)) as? NSDictionary)
  #expect(after.isEqual(before))
}

@Test(arguments: [".factory/hooks/hooks.json", ".factory/settings.json"])
func droidSetupRefusesToShadowExistingCommands(_ path: String) throws {
  let fixture = try HookFixture()
  defer { fixture.remove() }
  let original = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"other"}]}]}}"#
  let file = try fixture.write(path, original)
  #expect(throws: SwarmbellError.self) { try fixture.configure(.droid) }
  #expect(try Data(contentsOf: file) == Data(original.utf8))
  let hooksURL = fixture.home.appendingPathComponent(".factory/hooks.json")
  #expect(!FileManager.default.fileExists(atPath: hooksURL.path))
  #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
}

@Test func hookSetupRejectsInvalidSchemaAndDanglingLinksWithoutReplacingThem() throws {
  let fixture = try HookFixture()
  defer { fixture.remove() }
  let invalid = #"{"version":true,"hooks":{}}"#
  let file = try fixture.write(".copilot/hooks/swarmbell.json", invalid)
  #expect(throws: SwarmbellError.self) { try fixture.configure(.copilot) }
  #expect(try Data(contentsOf: file) == Data(invalid.utf8))
  let link = fixture.home.appendingPathComponent(".codeium/windsurf/hooks.json")
  try FileManager.default.createDirectory(
    at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
  let unavailable = fixture.home.appendingPathComponent("unavailable")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unavailable)
  #expect(throws: SwarmbellError.self) { try fixture.configure(.windsurf) }
  #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == unavailable.path)
  #expect(!FileManager.default.fileExists(atPath: fixture.marker.path))
}
