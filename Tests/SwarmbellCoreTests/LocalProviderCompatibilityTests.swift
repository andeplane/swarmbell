import Foundation
import Testing

@testable import SwarmbellCore

private let capturePath = ProcessInfo.processInfo.environment["SWARMBELL_COMPAT_DIR"]

private func captureDirectory() throws -> URL {
  let path = try #require(capturePath)
  try #require(!path.isEmpty)
  return URL(fileURLWithPath: path, isDirectory: true)
}

/// The compatibility job captures the same real CLI session in two phases.
/// Replay at the capture timestamp to keep the normal expiry checks active.
@Test(.enabled(if: capturePath != nil), arguments: [Harness.pi, .opencode, .codex, .grok])
func localProviderCompatibility(_ harness: Harness) async throws {
  struct Capture: Decodable {
    let now: TimeInterval
    let id: String
  }
  let root = try captureDirectory()
  let checks = try JSONDecoder().decode(
    [String: [String: Capture]].self,
    from: Data(contentsOf: root.appendingPathComponent("checks.json")))
  let key = harness.rawValue
  for phase in ["active", "finished"] {
    let folder = root.appendingPathComponent(phase)
    let provider: any AgentProvider
    switch harness {
    case .pi: provider = PiProvider(directory: folder.appendingPathComponent("pi"))
    case .opencode:
      provider = OpenCodeProvider(databaseURL: folder.appendingPathComponent("opencode.db"))
    case .codex: provider = CodexSessionProvider(root: folder.appendingPathComponent("codex"))
    case .grok: provider = GrokProvider(directory: folder.appendingPathComponent("grok/sessions"))
    default: throw SwarmbellError("Missing replay adapter for \(key)")
    }
    let capture = try #require(checks[phase]?[key])
    #expect(!capture.id.isEmpty)
    #expect(capture.id == checks["active"]?[key]?.id)
    let snapshot = await provider.poll(at: Date(timeIntervalSince1970: capture.now))
    #expect(snapshot.status.health != .unavailable, "\(key) \(phase): \(snapshot.status.message)")
    let session = try #require(
      snapshot.agents.first { $0.sessionID == capture.id }, "\(key) \(phase) session absent")
    #expect(session.harness == harness)
    #expect(session.state == (phase == "active" ? AgentState.working : AgentState.finished))
    #expect(snapshot.agents.filter { $0.state.isActive }.count == (phase == "active" ? 1 : 0))
  }
}

@Test(.enabled(if: capturePath != nil), arguments: [Harness.gemini, .copilot])
func hookCompatibility(_ harness: Harness) async throws {
  let folder = try captureDirectory().appendingPathComponent("hooks").appendingPathComponent(
    harness.rawValue)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let provider = HarnessHookProvider(harness, directory: directory)
  let events =
    harness == .gemini ? ("BeforeAgent", "AfterAgent") : ("userPromptSubmitted", "agentStop")
  func replay(_ name: String, at date: Date) async throws -> AgentRecord {
    let payload = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    try provider.receive(payload, event: name, at: date)
    let snapshot = await provider.poll(at: date)
    #expect(snapshot.agents.count == 1)
    return try #require(snapshot.agents.first, "Unrecognized \(harness.rawValue) \(name) hook")
  }
  let now = Date()
  let start = try await replay(events.0, at: now)
  let finish = try await replay(events.1, at: now.addingTimeInterval(1))
  #expect(!start.sessionID.isEmpty)
  #expect(start.harness == harness)
  #expect(start.id == finish.id)
  #expect(start.state == .working)
  #expect(finish.state == .finished)
}

/// An isolated Claude CLI can return an empty list. This checks enumeration only.
@Test(.enabled(if: capturePath != nil))
func claudeEnumerationCompatibility() throws {
  let data = try Data(contentsOf: captureDirectory().appendingPathComponent("claude.json"))
  let snapshot = try ClaudeProvider.decode(data, at: Date())
  #expect(snapshot.status.harness == .claudeCode)
  #expect(snapshot.status.health == .healthy)
}
