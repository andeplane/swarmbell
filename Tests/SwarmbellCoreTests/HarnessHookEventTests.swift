import Foundation
import Testing

@testable import SwarmbellCore

private let hookTime = Date(timeIntervalSince1970: 1_800_000_000)

private func decodeHook(_ harness: Harness, _ event: String, _ payload: String) throws
  -> AgentRecord?
{
  try HarnessHookEvent.decode(Data(payload.utf8), harness: harness, event: event, at: hookTime)
}

@Test func geminiHookDetectsPermissionAndDropsConversationData() throws {
  let working = try #require(
    try decodeHook(
      .gemini, "BeforeAgent",
      """
      {"session_id":"gemini-1","hook_event_name":"BeforeAgent","cwd":"/tmp/project",
       "transcript_path":"/private/SECRET","prompt":"SECRET","timestamp":"2099-01-01T00:00:00Z"}
      """))
  #expect(working.state == .working)
  #expect(working.lastSeen == hookTime)
  #expect(working.workspace == "/tmp/project")
  #expect(!String(decoding: try JSONEncoder().encode(working), as: UTF8.self).contains("SECRET"))
  let waiting = try #require(
    try decodeHook(
      .gemini, "Notification",
      #"{"session_id":"gemini-1","notification_type":"ToolPermission","message":"SECRET"}"#))
  #expect(waiting.id == working.id)
  #expect(waiting.state == .needsYou)
  #expect(waiting.reason == "Tool permission requested")
  #expect(
    try decodeHook(.gemini, "Notification", #"{"session_id":"one","notification_type":"Info"}"#)
      == nil)
  let payload = #"{"session_id":"gemini-1"}"#
  #expect(try decodeHook(.gemini, "BeforeTool", payload)?.state == .working)
  #expect(try decodeHook(.gemini, "AfterTool", payload)?.state == .working)
  #expect(try decodeHook(.gemini, "AfterAgent", payload)?.state == .finished)
  #expect(try decodeHook(.gemini, "SessionEnd", payload)?.state == .stopped)
}

@Test func copilotChildrenNeverReplaceTheParentOrMergeByAgentName() throws {
  let payload = #"{"sessionId":"cop-1","cwd":"/my/project","prompt":"SECRET"}"#
  let parent = try #require(try decodeHook(.copilot, "userPromptSubmitted", payload))
  #expect(parent.state == .working)
  #expect(parent.sessionID == "cop-1")
  #expect(!parent.isSubagent)
  let withoutID = #"{"sessionId":"cop-1","agentName":"explore"}"#
  #expect(try decodeHook(.copilot, "subagentStart", withoutID) == nil)
  #expect(try decodeHook(.copilot, "subagentStop", withoutID) == nil)
  let first = #"{"sessionId":"cop-1","agentId":"one","agentName":"explore","response":"SECRET"}"#
  let second = #"{"sessionId":"cop-1","agentId":"two","agentName":"explore"}"#
  let child = try #require(try decodeHook(.copilot, "postToolUse", first))
  let sibling = try #require(try decodeHook(.copilot, "subagentStart", second))
  let done = try #require(try decodeHook(.copilot, "subagentStop", first))
  #expect(child.id != parent.id)
  #expect(child.id != sibling.id)
  #expect(child.isSubagent && sibling.isSubagent)
  #expect(child.state == .working)
  #expect(child.id == done.id)
  #expect(done.state == .finished)
  #expect(!String(decoding: try JSONEncoder().encode(done), as: UTF8.self).contains("SECRET"))
  #expect(try decodeHook(.copilot, "agentStop", payload)?.state == .finished)
  #expect(
    try decodeHook(.copilot, "sessionEnd", #"{"sessionId":"cop-1","reason":"timeout"}"#)?.state
      == .failed)
  #expect(
    try decodeHook(.copilot, "sessionEnd", #"{"sessionId":"cop-1","reason":"abort"}"#)?.state
      == .stopped)
  #expect(!HarnessHookEvent.events(for: .copilot).contains("permissionRequest"))
  #expect(!HarnessHookEvent.events(for: .copilot).contains("preToolUse"))
}

@Test func droidSessionStartRequiresChildEvidenceAndIdleIsNotWaiting() throws {
  let root = #"{"session_id":"root","source":"startup"}"#
  #expect(try decodeHook(.droid, "SessionStart", root) == nil)
  #expect(try decodeHook(.droid, "UserPromptSubmit", root)?.state == .working)
  #expect(try decodeHook(.droid, "PreToolUse", root)?.state == .working)
  #expect(try decodeHook(.droid, "PostToolUse", root)?.state == .working)
  let child = #"{"session_id":"child","source":"startup","calling_session_id":"root"}"#
  let active = try #require(try decodeHook(.droid, "SessionStart", child))
  #expect(active.isSubagent)
  #expect(active.state == .working)
  #expect(try decodeHook(.droid, "SubagentStop", child)?.state == .finished)
  #expect(try decodeHook(.droid, "SubagentStop", root) == nil)
  let resume = #"{"session_id":"child","source":"resume","calling_session_id":"root"}"#
  #expect(try decodeHook(.droid, "SessionStart", resume) == nil)
  for type in ["permission_prompt", "elicitation_dialog", "idle_prompt"] {
    let notice = #"{"session_id":"root","notification_type":"\#(type)","message":"SECRET"}"#
    let record = try #require(try decodeHook(.droid, "Notification", notice))
    #expect(record.state == (type == "idle_prompt" ? .idle : .needsYou))
    #expect(record.reason != "SECRET")
  }
  #expect(try decodeHook(.droid, "Stop", root)?.state == .finished)
  #expect(try decodeHook(.droid, "SessionEnd", root)?.state == .stopped)
}

@Test func windsurfUsesConversationRatherThanTurnOrPrompt() throws {
  let start = try #require(
    try decodeHook(
      .windsurf, "pre_user_prompt",
      """
      {"agent_action_name":"pre_user_prompt","trajectory_id":"wind","execution_id":"one",
       "tool_info":{"user_prompt":"SECRET"}}
      """))
  let end = try #require(
    try decodeHook(
      .windsurf, "post_cascade_response",
      #"{"trajectory_id":"wind","execution_id":"one","tool_info":{"response":"SECRET"}}"#))
  let next = #"{"trajectory_id":"wind","execution_id":"two"}"#
  #expect(start.sessionID == "wind")
  #expect(start.state == .working)
  #expect(start.id == end.id)
  #expect(end.state == .finished)
  #expect(try decodeHook(.windsurf, "pre_run_command", next)?.id == start.id)
  #expect(try decodeHook(.windsurf, "pre_write_code", next)?.state == .working)
  #expect(
    !String(decoding: try JSONEncoder().encode([start, end]), as: UTF8.self).contains("SECRET"))
}

@Test func hookDecoderRejectsMalformedOrUnregisteredInput() throws {
  #expect(try decodeHook(.gemini, "BeforeAgent", #"{"cwd":"/tmp/myproject"}"#) == nil)
  #expect(try decodeHook(.copilot, "userPromptSubmitted", #"{"sessionId":"   "}"#) == nil)
  #expect(try decodeHook(.windsurf, "pre_user_prompt", #"{"execution_id":"one"}"#) == nil)
  #expect(
    try decodeHook(
      .gemini, "BeforeAgent", #"{"session_id":"gemini-1","hook_event_name":"AfterAgent"}"#) == nil)
  #expect(try decodeHook(.droid, "FutureHook", #"{"session_id":"one"}"#) == nil)
  #expect(try decodeHook(.codex, "BeforeAgent", #"{"session_id":"one"}"#) == nil)
  #expect(throws: SwarmbellError.self) { try decodeHook(.gemini, "BeforeAgent", "not JSON") }
  let oversized = String(repeating: "x", count: 1_048_576)
  #expect(throws: SwarmbellError.self) {
    try decodeHook(.droid, "Stop", #"{"session_id":"one","prompt":"\#(oversized)"}"#)
  }
}
