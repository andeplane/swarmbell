import CSQLite
import Foundation

/// Read the local SQLite activity index. Never start a server or read credentials,
/// message content, tool arguments, or generated session titles into Swarmbell.
public struct OpenCodeProvider: AgentProvider {
  public let harness = Harness.opencode
  private let databaseURL: URL

  public static var defaultDatabaseURL: URL {
    let env = ProcessInfo.processInfo.environment
    if let path = env["OPENCODE_DB"], path.hasPrefix("/") {
      return URL(fileURLWithPath: path)
    }
    let data: URL
    if let path = env["XDG_DATA_HOME"], path.hasPrefix("/") {
      data = URL(fileURLWithPath: path, isDirectory: true)
    } else {
      data = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
    }
    return data.appendingPathComponent("opencode/opencode.db")
  }

  public static var isConfigured: Bool {
    (try? defaultDatabaseURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
  }

  public init(databaseURL: URL = OpenCodeProvider.defaultDatabaseURL) {
    self.databaseURL = databaseURL
  }

  public func poll(at date: Date) async -> ProviderSnapshot {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard (try? databaseURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
      sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
    else { return .unavailable(.opencode, at: date, message: "OpenCode database unavailable") }
    sqlite3_busy_timeout(db, 100)
    // Bound expensive scans on older databases with no useful time index.
    sqlite3_progress_handler(db, 2_000_000, { _ in 1 }, nil)
    func hasTable(_ name: String) -> Bool {
      sqlite3_table_column_metadata(db, nil, name, nil, nil, nil, nil, nil, nil) == SQLITE_OK
    }
    // A CLI can still write v1 after creating v2 tables. Read both, preferring
    // v2 for migrated IDs so they cannot be counted a second time.
    var queries: [String] = []
    let current = hasTable("session_v2")
    if current {
      queries.append(Self.currentQuery(hasMessages: hasTable("session_message")))
    }
    if hasTable("session") && hasTable("message") {
      let unique = current ? " AND NOT EXISTS (SELECT 1 FROM session_v2 WHERE id = s.id)" : ""
      queries.append(Self.legacyQuery + unique)
    }
    guard !queries.isEmpty else {
      return .unavailable(
        .opencode, at: date,
        message: "OpenCode session tables unavailable. Try again while OpenCode is running.")
    }
    let sql = queries.joined(separator: " UNION ALL ") + " ORDER BY 4 DESC LIMIT 256"
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
      return .unavailable(.opencode, at: date, message: "Unsupported OpenCode session database")
    }
    sqlite3_bind_double(query, 1, (date.timeIntervalSince1970 - 180) * 1000)
    var records: [AgentRecord] = []
    var result = sqlite3_step(query)
    while result == SQLITE_ROW {
      defer { result = sqlite3_step(query) }
      func text(_ column: Int32) -> String? {
        sqlite3_column_text(query, column).map { String(cString: $0) }
      }
      let time = Date(timeIntervalSince1970: sqlite3_column_double(query, 3) / 1000)
      guard let id = text(0), !id.isEmpty, let state = text(4).flatMap(AgentState.init(rawValue:)),
        (-5...180).contains(date.timeIntervalSince(time))
      else { continue }
      let child = sqlite3_column_int(query, 2) != 0
      records.append(
        .init(
          harness: .opencode, sessionID: id,
          title: child ? "OpenCode subagent" : "OpenCode session",
          workspace: text(1), state: state, lastSeen: time, isSubagent: child))
    }
    guard result == SQLITE_DONE else {
      return .unavailable(.opencode, at: date, message: "OpenCode activity query interrupted")
    }
    return .init(
      status: .init(
        harness: .opencode, health: .partial,
        message:
          "Estimated from OpenCode activity in the last 3 minutes. Approvals are unavailable.",
        checkedAt: date, observesAttention: false,
        scope: "Up to 256 recent local OpenCode sessions",
        activityEstimated: true),
      agents: records)
  }

  private static func currentQuery(hasMessages: Bool) -> String {
    // In v2 time_suspended holds the current execution claim. time_idle can
    // still hold the end of a previous run. A metadata edit isn't progress.
    let progress =
      hasMessages
      ? "(SELECT time_updated FROM session_message WHERE session_id = s.id ORDER BY seq DESC LIMIT 1)"
      : "NULL"
    return """
      WITH recent AS (
        SELECT id, directory, parent_id, time_idle, idle_outcome, time_suspended,
          time_suspended IS NOT NULL AND (time_idle IS NULL OR time_idle < time_suspended) AS busy,
          CASE WHEN time_suspended IS NOT NULL THEN \(progress) END AS progress
        FROM session_v2 AS s
        WHERE time_archived IS NULL AND (time_suspended IS NOT NULL OR time_idle >= ?1)
          AND length(id) BETWEEN 1 AND 256
      )
      SELECT id, substr(directory, 1, 4096), coalesce(parent_id, '') <> '',
        CASE WHEN busy THEN max(time_suspended, coalesce(progress, 0)) ELSE time_idle END AS observed,
        CASE WHEN busy THEN 'working'
             WHEN idle_outcome = 'failed' THEN 'failed'
             WHEN idle_outcome = 'interrupted' THEN 'stopped'
             ELSE 'finished' END
      FROM recent WHERE observed >= ?1
      """
  }

  // Version 1 has no execution claim. Inspect only the latest message's state.
  private static let legacyQuery = """
    SELECT s.id, substr(s.directory, 1, 4096), coalesce(s.parent_id, '') <> '', m.time_updated,
      CASE WHEN length(cast(m.data AS blob)) > 1048576 OR NOT json_valid(m.data) THEN 'unknown'
           WHEN json_extract(m.data, '$.role') = 'user' THEN 'working'
           WHEN json_extract(m.data, '$.role') IS NOT 'assistant' THEN 'unknown'
           WHEN json_extract(m.data, '$.error.name') = 'MessageAbortedError' THEN 'stopped'
           WHEN json_extract(m.data, '$.error') IS NOT NULL THEN 'failed'
           WHEN json_extract(m.data, '$.finish') = 'tool-calls' THEN 'working'
           WHEN json_extract(m.data, '$.time.completed') IS NOT NULL THEN 'finished'
           ELSE 'working' END
    FROM session AS s JOIN message AS m ON m.id = (
      SELECT id FROM message WHERE session_id = s.id ORDER BY time_created DESC, id DESC LIMIT 1
    )
    WHERE s.time_archived IS NULL AND s.time_updated >= ?1 AND m.time_updated >= ?1
      AND length(s.id) BETWEEN 1 AND 256
    """
}
