import Foundation
import Testing

@testable import SwarmbellCore

private struct HookStore {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let harness: Harness

  var provider: HarnessHookProvider { HarnessHookProvider(harness, directory: directory) }
  func time(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

  func send(_ event: String, _ json: String, after seconds: TimeInterval = 0) throws {
    try provider.receive(Data(json.utf8), event: event, at: time(seconds))
  }

  func records() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }
  }

  func remove() { try? FileManager.default.removeItem(at: directory) }
}

@Test func hookReceiptPersistsOnePrivateStatePerSession() async throws {
  let store = HookStore(harness: .gemini)
  defer { store.remove() }
  let manager = FileManager.default
  let payload = """
    {"session_id":"test-session","cwd":"/project","prompt":"SECRET","message":"SECRET",
     "transcript_path":"/SECRET","tool_input":{"command":"SECRET"},"tool_response":"SECRET"}
    """
  try store.send("Unknown", payload)
  #expect(!manager.fileExists(atPath: store.directory.path))
  try store.send("BeforeAgent", payload)
  try store.send("BeforeTool", payload, after: 5)
  try store.send("AfterTool", payload, after: 10)
  let records = try store.records()
  #expect(records.count == 1)
  let file = try #require(records.first)
  #expect(!file.lastPathComponent.contains("test-session"))
  let contents = try String(contentsOf: file, encoding: .utf8)
  #expect(!contents.contains("SECRET"))
  let folderInfo = try manager.attributesOfItem(atPath: store.directory.path)
  let fileInfo = try manager.attributesOfItem(atPath: file.path)
  #expect((folderInfo[.posixPermissions] as? NSNumber)?.intValue == 0o700)
  #expect((fileInfo[.posixPermissions] as? NSNumber)?.intValue == 0o600)

  let progress = await store.provider.poll(at: store.time(10))
  let row = try #require(progress.agents.first)
  #expect(row.lastSeen == store.time(10))
  #expect(row.changedAt == store.now)
  #expect(row.sessionID == "test-session")
  #expect(row.state == .working)
  #expect(progress.status.observesAttention)
  let notification = """
    {"session_id":"test-session","notification_type":"ToolPermission","message":"SECRET"}
    """
  try store.send("Notification", notification, after: 12)
  let waiting = await store.provider.poll(at: store.time(13))
  #expect(waiting.agents.first?.workspace == "/project")
  #expect(waiting.agents.first?.changedAt == store.time(12))
  #expect(waiting.agents.first?.state == .needsYou)
  let saved = try String(contentsOf: file, encoding: .utf8)
  #expect(!saved.contains("SECRET"))
}

@Test func droidChildKeepsItsIdentityThroughSparseHooksAndQuietPeriods() async throws {
  let store = HookStore(harness: .droid)
  defer { store.remove() }
  let start = """
    {"session_id":"child","calling_session_id":"parent","source":"startup","cwd":"/project"}
    """
  let tool = #"{"session_id":"child"}"#
  try store.send("SessionStart", start)
  try store.send("PostToolUse", tool, after: 10)
  let monitor = AgentMonitor(providers: [store.provider], countSubagents: true)
  let active = await monitor.refresh(at: store.time(190))
  #expect(active.activeSubagents == 1)
  #expect(active.activeAgents == 0)
  #expect(active.agents.first?.workspace == "/project")
  let stale = await monitor.refresh(at: store.time(191))
  #expect(stale.counts.active == 0)
  #expect(stale.agents.first?.freshness == .stale)
  try store.send("PreToolUse", tool, after: 200)
  let resumed = await store.provider.poll(at: store.time(201))
  #expect(resumed.agents.first?.changedAt == store.time(200))
  #expect(resumed.agents.first?.isSubagent == true)
  try store.send("Stop", tool, after: 202)
  let finished = await store.provider.poll(at: store.time(500))
  #expect(finished.agents.first?.state == .finished)
  #expect(finished.agents.first?.freshness == .current)
  #expect(finished.agents.first?.isSubagent == true)
}

@Test func olderHookCannotReopenAFinishedTurn() async throws {
  let store = HookStore(harness: .gemini)
  defer { store.remove() }
  let payload = #"{"session_id":"session"}"#
  try store.send("BeforeAgent", payload)
  try store.send("AfterAgent", payload, after: 20)
  try store.send("AfterTool", payload, after: 19)
  try store.send("BeforeTool", payload, after: 8)
  let result = await store.provider.poll(at: store.time(21))
  #expect(result.agents.first?.state == .finished)
  #expect(result.agents.first?.lastSeen == store.time(20))
  try store.send("BeforeAgent", payload, after: 22)
  let nextTurn = await store.provider.poll(at: store.time(23))
  #expect(nextTurn.agents.first?.state == .working)
  #expect(nextTurn.agents.first?.changedAt == store.time(22))
}

@Test func windsurfRejectsLateResponsesAfterSparseToolUpdates() async throws {
  let store = HookStore(harness: .windsurf)
  defer { store.remove() }
  let first = #"{"trajectory_id":"conversation","execution_id":"1"}"#
  let second = #"{"trajectory_id":"conversation","execution_id":"2"}"#
  try store.send("pre_user_prompt", first)
  try store.send("pre_user_prompt", second, after: 3)
  try store.send("pre_write_code", #"{"trajectory_id":"conversation"}"#, after: 4)
  try store.send("post_cascade_response", first, after: 5)
  let current = await store.provider.poll(at: store.time(5))
  #expect(current.agents.count == 1)
  #expect(current.agents.first?.state == .working)
  #expect(current.agents.first?.lastSeen == store.time(4))
  try store.send("post_cascade_response", second, after: 6)
  let completed = await store.provider.poll(at: store.time(7))
  #expect(completed.agents.first?.state == .finished)
}

@Test func copilotChildrenRemainDistinctAndCannotOutliveAnEndedParent() async throws {
  let store = HookStore(harness: .copilot)
  defer { store.remove() }
  let root = #"{"sessionId":"root"}"#
  let one = #"{"sessionId":"root","agentId":"one"}"#
  let two = #"{"sessionId":"root","agentId":"two"}"#
  try store.send("userPromptSubmitted", root)
  try store.send("subagentStart", one, after: 1)
  try store.send("subagentStart", two, after: 2)
  try store.send("subagentStop", one, after: 3)
  let monitor = AgentMonitor(providers: [store.provider], countSubagents: true)
  let current = await monitor.refresh(at: store.time(4))
  #expect(current.agents.count == 3)
  #expect(current.activeSubagents == 1)
  #expect(current.activeAgents == 1)
  try store.send("agentStop", root, after: 5)
  let done = await monitor.refresh(at: store.time(6))
  #expect(done.counts.active == 0)
  #expect(done.activeSubagents == 0)
  try store.send("userPromptSubmitted", root, after: 7)
  let next = await monitor.refresh(at: store.time(8))
  #expect(next.activeAgents == 1)
  #expect(next.activeSubagents == 0)
  #expect(done.agents.first { $0.sessionID == "root:agent:two" }?.freshness == .stale)
}

@Test func hookExpiryCleansOnlyOwnedRecordsAndRejectsFutureDates() async throws {
  let store = HookStore(harness: .gemini)
  defer { store.remove() }
  try store.send("BeforeAgent", #"{"session_id":"test"}"#)
  let owned = try #require(try store.records().first)
  let unrelated = store.directory.appendingPathComponent("unrelated.json")
  try FileManager.default.copyItem(at: owned, to: unrelated)
  let future = await store.provider.poll(at: store.time(-6))
  #expect(future.agents.isEmpty)
  let valid = await store.provider.poll(at: store.time(1))
  #expect(valid.agents.count == 1)
  let expired = await store.provider.poll(at: store.time(HarnessHookProvider.retention + 1))
  #expect(expired.agents.isEmpty)
  #expect(expired.status.health == .unavailable)
  #expect(!FileManager.default.fileExists(atPath: owned.path))
  #expect(FileManager.default.fileExists(atPath: unrelated.path))
}
