import Foundation
import Testing

@testable import SwarmbellCore

private struct GrokFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let now = Date(timeIntervalSince1970: 1_735_689_600)
  var provider: GrokProvider { GrokProvider(directory: root) }

  func event(_ fields: String) -> String {
    #"{"ts":"2025-01-01T00:00:00.000Z",\#(fields)}"# + "\n"
  }

  func start(_ id: String, role: String = "primary") -> String {
    event(
      #""type":"turn_started","session_id":"\#(id)","schema_version":"1.0","session_relationship":"\#(role)""#
    )
  }

  @discardableResult
  func write(_ id: String, _ log: String, kind: String = "headless") throws -> URL {
    let dir = root.appendingPathComponent("work").appendingPathComponent(id)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let summary = #"""
      {"info":{"cwd":"/project"},"session_kind":"\#(kind)","title":"secret prompt","parent_session_id":"prior"}
      """#
    try Data(summary.utf8).write(to: dir.appendingPathComponent("summary.json"))
    let url = dir.appendingPathComponent("events.jsonl")
    try Data(log.utf8).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    return url
  }
}

@Test func grokBuildReadsTurnAndPermissionEventsWithoutSavingConversationContent() async throws {
  let f = GrokFixture()
  defer { try? FileManager.default.removeItem(at: f.root) }
  var log = f.start("root") + f.event(#""type":"permission_requested","tool_name":"shell""#)
  log += f.event(#""type":"first_token""#)
  try f.write("root", log, kind: "fork")
  try f.write("worker", f.start("worker"), kind: "subagent_fork")
  try f.write("child", f.start("child", role: "subagent"))
  let snapshot = await f.provider.poll(at: f.now)
  #expect(snapshot.status.health == .partial)
  #expect(snapshot.status.observesAttention)
  #expect(snapshot.status.activityEstimated == true)
  #expect(snapshot.agents.count == 3)
  #expect(snapshot.agents.filter(\.isSubagent).map(\.sessionID).sorted() == ["child", "worker"])
  let root = try #require(snapshot.agents.first { $0.sessionID == "root" })
  #expect(root.state == .needsYou)
  #expect(root.workspace == "/project")
  #expect(root.navigation.kind == .copySessionID)
  let encoded = try JSONEncoder().encode(root)
  #expect(!String(decoding: encoded, as: UTF8.self).contains("secret prompt"))

  log += f.event(#""type":"permission_resolved","decision":"allow""#)
  try f.write("root", log)
  let resumed = await f.provider.poll(at: f.now)
  #expect(resumed.agents.allSatisfy { $0.state == .working })
  log += f.event(#""type":"turn_ended","outcome":"completed""#)
  log += f.event(#""type":"tool_completed""#)
  try f.write("root", log + "{")
  let ended = await f.provider.poll(at: f.now)
  #expect(ended.agents.first { $0.sessionID == "root" }?.state == .finished)
}

@Test func grokBuildHonorsTurnBoundariesFreshnessAndFormat() async throws {
  let f = GrokFixture()
  defer { try? FileManager.default.removeItem(at: f.root) }
  let absent = await f.provider.poll(at: f.now)
  #expect(absent.status.health == .unavailable)
  try f.write("new", f.start("new").replacingOccurrences(of: "1.0", with: "2.0"))
  let unsupported = await f.provider.poll(at: f.now)
  #expect(unsupported.status.health == .unavailable)
  #expect(unsupported.agents.isEmpty)
  let padding = String(repeating: "x", count: 70_000) + "\n"
  try f.write("long", padding + f.event(#""type":"phase_changed","phase":"permission_prompt""#))
  try f.write("error", f.start("error") + f.event(#""type":"turn_ended","outcome":"error""#))
  let cancel = f.event(#""type":"turn_ended","outcome":"cancelled""#)
  try f.write("old", f.start("old") + cancel)
  try f.write("again", f.start("again") + cancel + f.start("again"))
  let current = await f.provider.poll(at: f.now)
  let states = Dictionary(uniqueKeysWithValues: current.agents.map { ($0.sessionID, $0.state) })
  #expect(states == ["long": .needsYou, "error": .failed, "old": .stopped, "again": .working])
  let stale = await f.provider.poll(at: f.now.addingTimeInterval(181))
  #expect(stale.agents.isEmpty)
  let future = await f.provider.poll(at: f.now.addingTimeInterval(-10))
  #expect(future.agents.isEmpty)
}

@Test func grokBuildIgnoresLinksAndUnrelatedTranscripts() async throws {
  let f = GrokFixture()
  defer { try? FileManager.default.removeItem(at: f.root) }
  let url = try f.write("test", f.start("test"))
  let transcript = url.deletingLastPathComponent().appendingPathComponent("updates.jsonl")
  try FileManager.default.moveItem(at: url, to: transcript)
  try FileManager.default.createSymbolicLink(at: url, withDestinationURL: transcript)
  let linked = await f.provider.poll(at: f.now)
  #expect(linked.agents.isEmpty)
}
