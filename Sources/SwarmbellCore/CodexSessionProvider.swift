import CSQLite
import Foundation

/// Local activity estimate for ChatGPT builds without the desktop IPC broker.
struct CodexSessionProvider: AgentProvider {
  let harness = Harness.codex
  let root: URL
  static let lifetime: TimeInterval = 180

  func poll(at date: Date) async -> ProviderSnapshot {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard
      sqlite3_open_v2(
        root.appendingPathComponent("state_5.sqlite").path, &db,
        SQLITE_OPEN_READONLY, nil) == SQLITE_OK
    else {
      return .unavailable(.codex, at: date, message: "Codex session index unavailable")
    }
    sqlite3_busy_timeout(db, 100)
    // Older Codex indexes have no nickname. Never substitute the prompt-derived title.
    let hasNickname =
      sqlite3_table_column_metadata(
        db, nil, "threads", "agent_nickname", nil, nil, nil, nil, nil) == SQLITE_OK
    let sql = """
      SELECT id, rollout_path, substr(name,1,120), cwd, source,
        \(hasNickname ? "substr(agent_nickname,1,120)" : "NULL")
      FROM threads WHERE archived = 0 AND updated_at >= ?
      ORDER BY updated_at DESC LIMIT 256
      """
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
      return .unavailable(.codex, at: date, message: "Unsupported Codex session index")
    }
    sqlite3_bind_int64(query, 1, Int64(date.timeIntervalSince1970 - Self.lifetime))
    let sessions = root.appendingPathComponent("sessions").resolvingSymlinksInPath().path + "/"
    var agents: [AgentRecord] = []
    var result = sqlite3_step(query)
    var candidates = 0
    while result == SQLITE_ROW {
      defer { result = sqlite3_step(query) }
      func field(_ index: Int32) -> String {
        sqlite3_column_text(query, index).map { String(cString: $0) } ?? ""
      }
      let source = CodexThreadSource(field(4))
      guard source != .guardian else { continue }
      candidates += 1
      let id = field(0)
      let url = URL(fileURLWithPath: field(1)).resolvingSymlinksInPath()
      guard UUID(uuidString: id) != nil, url.path.hasPrefix(sessions),
        url.lastPathComponent.hasSuffix("-\(id).jsonl"),
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
        let event = Self.latestEvent(in: url, at: date)
      else { continue }
      let navigation = CodexDesktopProvider.threadURL(sessionID: id).map {
        Navigation(
          kind: .openDesktopThread, explanation: "Open the Codex conversation.",
          url: $0.absoluteString)
      }
      var title = field(2).trimmingCharacters(in: .whitespacesAndNewlines)
      if title.isEmpty && source == .subagent {
        title = field(5).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      agents.append(
        .init(
          harness: .codex, sessionID: id,
          title: title.isEmpty ? "Codex session" : title, workspace: field(3),
          state: event.state, lastSeen: event.time,
          isSubagent: source == .subagent, navigation: navigation))
    }
    guard result == SQLITE_DONE, candidates == 0 || !agents.isEmpty else {
      return .unavailable(.codex, at: date, message: "No readable recent Codex events")
    }
    return .init(
      status: .init(
        harness: .codex, health: .partial,
        message:
          "Estimated from local Codex events in the last 3 minutes. Quiet turns may be missed and approvals are unavailable.",
        checkedAt: date, observesAttention: false, scope: "Up to 256 recent local sessions",
        activityEstimated: true),
      agents: agents)
  }

  // A turn start may be megabytes behind the latest progress. Read only complete
  // lines in a bounded tail and ignore metadata edits after a terminal event.
  static func latestEvent(in url: URL, at date: Date) -> (state: AgentState, time: Date)? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    let limit = 128 * 1024
    guard let size = try? file.seekToEnd(),
      (try? file.seek(toOffset: size - min(size, UInt64(limit)))) != nil,
      let tail = try? file.read(upToCount: limit)
    else { return nil }
    let lines = tail.split(separator: 10, omittingEmptySubsequences: false).dropLast()
    for line in lines.dropFirst(size > UInt64(limit) ? 1 : 0).reversed() {
      guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        row["type"] as? String == "event_msg",
        let payload = row["payload"] as? [String: Any],
        let type = payload["type"] as? String,
        let timestamp = row["timestamp"] as? String
      else { continue }
      let state: AgentState
      switch type {
      case "task_complete": state = .finished
      case "turn_aborted": state = .stopped
      case "task_started", "token_count", "item_started", "item_completed",
        "raw_response_completed", "agent_message", "exec_command_begin", "exec_command_end":
        state = .working
      default: continue
      }
      guard
        let time = (try? Date(timestamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
          ?? (try? Date(timestamp, strategy: .iso8601)),
        (-5...lifetime).contains(date.timeIntervalSince(time))
      else { return nil }
      return (state, time)
    }
    return nil
  }
}
