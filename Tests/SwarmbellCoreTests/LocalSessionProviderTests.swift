import Foundation
import Testing

@testable import SwarmbellCore

@Test func piUsesRecentMessagesAndIgnoresForkLineage() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let provider = PiProvider(directory: root)
  let now = Date()
  let missing = await provider.poll(at: now)
  #expect(missing.status.health == .unavailable)
  let project = root.appendingPathComponent("--dev-app--")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  let file = project.appendingPathComponent("session.jsonl")
  let header =
    #"{"type":"session","version":3,"id":"s1","cwd":"/dev/app","parentSession":"fork.jsonl"}"#
  func message(_ role: String, _ stop: String, at date: Date) -> String {
    let time = date.ISO8601Format()
    return
      #"{"type":"message","timestamp":"\#(time)","message":{"role":"\#(role)","stopReason":"\#(stop)","content":"private text"}}"#
  }
  let start = header + "\n" + message("user", "", at: now) + "\n"
  for (role, stop, expected) in [
    ("user", "", AgentState.working), ("assistant", "toolUse", .working),
    ("toolResult", "", .working), ("assistant", "stop", .finished),
    ("assistant", "aborted", .stopped), ("assistant", "error", .failed),
  ] {
    let line = message(role, stop, at: now)
    try Data((start + line + "\n" + "{").utf8).write(to: file)
    let snapshot = await provider.poll(at: now)
    let agent = try #require(snapshot.agents.first)
    #expect(snapshot.status.activityEstimated == true)
    #expect(!snapshot.status.observesAttention)
    #expect(agent.state == expected)
    #expect(agent.workspace == "/dev/app")
    #expect(!agent.isSubagent)
    let record = try JSONEncoder().encode(agent)
    #expect(!String(decoding: record, as: UTF8.self).contains("private text"))
  }
  // A copy can have a recent mtime but stale embedded activity.
  let old = message("user", "", at: now.addingTimeInterval(-181))
  try Data((header + "\n" + old + "\n").utf8).write(to: file)
  let stale = await provider.poll(at: now)
  #expect(stale.agents.isEmpty)
}

@Test func openCodeUsesExecutionClaimsAndParentIDs() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("opencode.db")
  let now = Date(timeIntervalSince1970: 10_000)
  let provider = OpenCodeProvider(databaseURL: url)
  let missing = await provider.poll(at: now)
  #expect(missing.status.health == .unavailable)
  #expect(!FileManager.default.fileExists(atPath: url.path))
  let db = try HistoryDatabase(url: url)
  try db.execute(
    """
    CREATE TABLE session_v2(id TEXT, parent_id TEXT, directory TEXT, time_archived INTEGER,
      time_suspended INTEGER, time_idle INTEGER, idle_outcome TEXT)
    """)
  try db.execute("CREATE TABLE session_message(session_id TEXT, seq INTEGER, time_updated INTEGER)")
  try db.execute(
    """
    INSERT INTO session_v2 VALUES
      ('main', NULL, '/dev/app', NULL, 9999000, 9980000, 'succeeded'),
      ('child', 'main', '/dev/app', NULL, 9000000, NULL, NULL),
      ('stale', NULL, '/dev/app', NULL, 9000000, NULL, NULL),
      ('archived', NULL, '/dev/app', 10000000, 9999000, NULL, NULL),
      ('future', NULL, '/dev/app', NULL, 11000000, NULL, NULL),
      ('failure', NULL, '/dev/app', NULL, NULL, 9999000, 'failed')
    """)
  try db.execute("INSERT INTO session_message VALUES ('child', 2, 9998000)")
  let active = await provider.poll(at: now)
  #expect(active.status.activityEstimated == true)
  #expect(active.agents.count == 3)
  #expect(active.agents.filter { $0.state.isActive }.count == 2)
  #expect(active.agents.first { $0.sessionID == "child" }?.isSubagent == true)
  #expect(active.agents.first { $0.sessionID == "failure" }?.state == .failed)
  try db.execute(
    "UPDATE session_v2 SET time_idle=10000000, time_suspended=NULL, idle_outcome='succeeded' WHERE id='main'"
  )
  let ended = await provider.poll(at: now)
  #expect(ended.agents.first { $0.sessionID == "main" }?.state == .finished)
}

@Test func openCodeLegacyUsesLatestMessageOnly() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("opencode.db")
  let now = Date(timeIntervalSince1970: 10_000)
  let provider = OpenCodeProvider(databaseURL: url)
  let db = try HistoryDatabase(url: url)
  try db.execute(
    "CREATE TABLE session(id TEXT, parent_id TEXT, directory TEXT, time_archived INTEGER, time_updated INTEGER)"
  )
  try db.execute(
    "CREATE TABLE message(id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT)"
  )
  try db.execute("INSERT INTO session VALUES('s1',NULL,'/app',NULL,10000000)")
  try db.execute(
    #"INSERT INTO message VALUES('m1','s1',9999000,9999000,'{"role":"user"}')"#)
  let active = await provider.poll(at: now)
  #expect(active.agents.first?.state == .working)
  try db.execute(
    """
    CREATE TABLE session_v2(id TEXT, parent_id TEXT, directory TEXT, time_archived INTEGER,
      time_suspended INTEGER, time_idle INTEGER, idle_outcome TEXT)
    """)
  let mixed = await provider.poll(at: now)
  #expect(mixed.agents.first?.state == .working)
  try db.execute(
    #"INSERT INTO message VALUES('m2','s1',10000000,10000000,'{"role":"assistant","time":{"completed":10000000}}')"#
  )
  let ended = await provider.poll(at: now)
  #expect(ended.agents.first?.state == .finished)
  try db.execute("INSERT INTO session_v2 VALUES ('s1',NULL,'/app',NULL,10000000,NULL,NULL)")
  let migrated = await provider.poll(at: now)
  #expect(migrated.agents.map(\.state) == [.working])
}
