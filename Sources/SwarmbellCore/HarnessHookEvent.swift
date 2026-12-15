import Foundation

/// Converts a single command hook into session metadata. Prompt, response, transcript
/// and tool fields are never decoded into the record or included in diagnostics.
public enum HarnessHookEvent {
  public static func events(for harness: Harness) -> [String] {
    switch harness {
    case .gemini:
      ["BeforeAgent", "BeforeTool", "AfterTool", "AfterAgent", "Notification", "SessionEnd"]
    case .copilot:
      [
        "userPromptSubmitted", "postToolUse", "agentStop", "sessionEnd", "subagentStart",
        "subagentStop",
      ]
    case .droid:
      [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification",
        "Stop", "SubagentStop", "SessionEnd",
      ]
    case .windsurf:
      ["pre_user_prompt", "pre_run_command", "pre_write_code", "post_cascade_response"]
    default: []
    }
  }

  private struct Metadata: Decodable {
    enum CodingKeys: String, CodingKey {
      case sessionID = "session_id"
      case hookEventName = "hook_event_name"
      case notificationType = "notification_type"
      case cwd
      case sessionId
      case agentId
      case parentAgentId
      case reason
      case callingSessionId = "calling_session_id"
      case source
      case trajectoryId = "trajectory_id"
      case agentActionName = "agent_action_name"
    }

    let sessionID, hookEventName, notificationType, cwd: String?
    let sessionId, agentId, parentAgentId, reason: String?
    let callingSessionId, source: String?
    let trajectoryId, agentActionName: String?
  }

  private static func validID(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.utf8.count <= 256,
      !value.contains(":agent:"), !value.contains("/"), value != ".", value != "..",
      value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    else { return nil }
    return value
  }

  public static func decode(
    _ data: Data, harness: Harness, event: String, at date: Date
  ) throws -> AgentRecord? {
    guard events(for: harness).contains(event) else { return nil }
    guard data.count <= 1_048_576,
      let input = try? JSONDecoder().decode(Metadata.self, from: data)
    else { throw SwarmbellError("Invalid lifecycle hook input") }
    // Copilot command hooks use a configured event argument and camelCase payloads.
    // Where the harness supplies its own event name, the two must agree.
    if let name = input.hookEventName, name != event { return nil }
    if let name = input.agentActionName, name != event { return nil }
    let sourceID: String?
    switch harness {
    case .copilot: sourceID = input.sessionId
    case .windsurf: sourceID = input.trajectoryId
    default: sourceID = input.sessionID
    }
    guard let sessionID = validID(sourceID) else { return nil }

    var id = sessionID
    var displayID = sessionID
    var subagent = false
    var reason: String?
    let state: AgentState
    switch harness {
    case .gemini:
      switch event {
      case "BeforeAgent", "BeforeTool", "AfterTool": state = .working
      case "AfterAgent": state = .finished
      case "SessionEnd": state = .stopped
      case "Notification":
        guard input.notificationType == "ToolPermission" else { return nil }
        state = .needsYou
        reason = "Tool permission requested"
      default: return nil
      }
    case .copilot:
      // Agent names describe roles. Only an agentId can distinguish two parallel
      // instances of the same role within a shared Copilot session.
      if input.agentId != nil || input.parentAgentId != nil || event.hasPrefix("subagent") {
        guard let child = validID(input.agentId) else { return nil }
        id += ":agent:" + child
        displayID = child
        subagent = true
      }
      switch event {
      case "userPromptSubmitted", "postToolUse", "subagentStart": state = .working
      case "agentStop", "subagentStop": state = .finished
      case "sessionEnd":
        switch input.reason {
        case "complete": state = .finished
        case "error", "timeout": state = .failed
        default: state = .stopped
        }
      default: return nil
      }
    case .droid:
      // Droid children have their own session IDs. An older SubagentStop format
      // reported the parent's ID and lacked callingSessionId. Ignore it.
      if input.callingSessionId != nil {
        guard let parent = validID(input.callingSessionId), parent != sessionID else {
          return nil
        }
        subagent = true
      }
      switch event {
      case "SessionStart":
        guard subagent, input.source == "startup" else { return nil }
        state = .working
      case "UserPromptSubmit", "PreToolUse", "PostToolUse": state = .working
      case "Notification":
        switch input.notificationType {
        case "permission_prompt":
          state = .needsYou
          reason = "Tool permission requested"
        case "elicitation_dialog":
          state = .needsYou
          reason = "Input requested"
        case "idle_prompt": state = .idle
        default: return nil
        }
      case "Stop": state = .finished
      case "SubagentStop":
        guard subagent else { return nil }
        state = .finished
      case "SessionEnd": state = .stopped
      default: return nil
      }
    case .windsurf:
      state = event == "post_cascade_response" ? .finished : .working
    default: return nil
    }

    var workspace: String?
    if harness != .windsurf, let cwd = input.cwd, cwd.hasPrefix("/"), cwd.utf8.count <= 4096,
      cwd.rangeOfCharacter(from: .controlCharacters) == nil
    {
      workspace = cwd
    }
    return AgentRecord(
      harness: harness, sessionID: id,
      title: "\(harness.displayName) session \(displayID.prefix(8))",
      workspace: workspace, state: state, reason: reason, lastSeen: date, isSubagent: subagent)
  }
}
