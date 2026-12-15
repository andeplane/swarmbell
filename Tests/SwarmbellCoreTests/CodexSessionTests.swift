import Foundation
import Testing

@testable import SwarmbellCore

@Test func localCodexEventsRespectTurnBoundariesAndAge() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let now = try Date("2026-12-14T12:00:00Z", strategy: .iso8601)
  func event(_ type: String) -> String {
    #"{"timestamp":"2026-12-14T12:00:00.000Z","type":"event_msg","payload":{"type":"\#(type)"}}"#
      + "\n"
  }
  var log = String(repeating: "x", count: 140000) + "\n" + event("token_count")
  try Data(log.utf8).write(to: url)
  #expect(CodexSessionProvider.latestEvent(in: url, at: now)?.state == .working)
  #expect(CodexSessionProvider.latestEvent(in: url, at: now.addingTimeInterval(181)) == nil)
  log += event("task_complete") + event("thread_settings_applied")
  try Data((log + "{").utf8).write(to: url)
  #expect(CodexSessionProvider.latestEvent(in: url, at: now)?.state == .finished)
  log += event("task_started") + event("turn_aborted")
  try Data(log.utf8).write(to: url)
  #expect(CodexSessionProvider.latestEvent(in: url, at: now)?.state == .stopped)
}

@Test func indexedCodexSessionsUseChildNicknamesWhenAvailableAndSkipGuardians() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let sessions = root.appendingPathComponent("sessions")
  try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
  let database = try HistoryDatabase(url: root.appendingPathComponent("state_5.sqlite"))
  try database.execute(
    """
    CREATE TABLE threads(id TEXT, rollout_path TEXT, name TEXT, cwd TEXT, source TEXT,
      archived INTEGER, updated_at INTEGER)
    """)
  let now = try Date("2026-12-14T12:00:00Z", strategy: .iso8601)
  let provider = CodexSessionProvider(root: root)
  func insert(_ source: String, name: String? = nil) throws {
    let id = UUID().uuidString
    let url = sessions.appendingPathComponent("rollout-\(id).jsonl")
    let event =
      #"{"timestamp":"2026-12-14T12:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#
    try Data((event + "\n").utf8).write(to: url)
    try database.execute(
      "INSERT INTO threads VALUES(?,?,?,'/project',?,0,?)",
      [
        .text(id), .text(url.path), name.map(SQLValue.text) ?? .null, .text(source),
        .integer(Int(now.timeIntervalSince1970)),
      ])
  }
  try insert(#"{"subagent":{"other":"guardian"}}"#)
  let internalOnly = await provider.poll(at: now)
  #expect(internalOnly.status.health == .partial)
  #expect(internalOnly.agents.isEmpty)

  let spawned = #"{"subagent":{"thread_spawn":{"depth":1}}}"#
  try insert(spawned)
  try insert(spawned, name: "guardian")
  try insert("vscode", name: "")
  let legacy = await provider.poll(at: now)
  #expect(legacy.agents.count == 3)
  #expect(
    legacy.agents.filter(\.isSubagent).map(\.title).sorted() == ["Codex session", "guardian"])
  try database.execute("ALTER TABLE threads ADD COLUMN agent_nickname TEXT DEFAULT 'Orbit'")
  let modern = await provider.poll(at: now)
  #expect(modern.status.activityEstimated == true)
  #expect(modern.agents.filter(\.isSubagent).map(\.title).sorted() == ["Orbit", "guardian"])
  #expect(modern.agents.filter { !$0.isSubagent }.map(\.title) == ["Codex session"])
}

@Test func sessionTimestampPreservesFullDateWithAndWithoutFractions() throws {
  let midnight = Date(timeIntervalSince1970: 1_735_689_600)
  #expect(SessionTimestamp.parse("2025-01-01T00:00:00Z") == midnight)
  #expect(SessionTimestamp.parse("2025-01-01T00:00:00.000Z") == midnight)
  #expect(
    SessionTimestamp.parse("2025-01-01T01:00:00.125+01:00") == midnight.addingTimeInterval(0.125))
  #expect(SessionTimestamp.parse("00:00:00.125Z") == nil)
}
