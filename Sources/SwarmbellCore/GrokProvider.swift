import Foundation

/// Grok Build's per-session lifecycle stream. No prompts, command lines, tool
/// arguments or chat transcripts are needed to follow a local turn.
public struct GrokProvider: AgentProvider {
  public let harness = Harness.grok
  private let directory: URL
  private static let lifetime: TimeInterval = 180

  public static var defaultSessionsDirectory: URL {
    if let home = ProcessInfo.processInfo.environment["GROK_HOME"], !home.isEmpty {
      return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("sessions")
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/sessions")
  }

  public static var isConfigured: Bool {
    (try? defaultSessionsDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }

  public init(directory: URL = GrokProvider.defaultSessionsDirectory) {
    self.directory = directory
  }

  public func poll(at date: Date) async -> ProviderSnapshot {
    guard
      let folders = FileManager.default.enumerator(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles])
    else { return .unavailable(.grok, at: date, message: "Grok Build sessions unavailable") }

    // Only <encoded-cwd>/<session-id>/events.jsonl belongs to the lifecycle stream.
    // Avoid descending into the session's worktrees, conversations and attachments.
    var logs: [(URL, Date)] = []
    var foundLog = false
    for case let folder as URL in folders.prefix(4096) {
      guard let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        info.isDirectory == true, info.isSymbolicLink != true, folders.level == 2
      else { continue }
      folders.skipDescendants()
      let log = folder.appendingPathComponent("events.jsonl")
      guard let modified = Self.regularFile(log)?.contentModificationDate else { continue }
      foundLog = true
      if date.timeIntervalSince(modified) <= Self.lifetime { logs.append((log, modified)) }
    }
    var sessions: [String: AgentRecord] = [:]
    for (url, _) in logs.sorted(by: { $0.1 > $1.1 }).prefix(128) {
      guard let record = Self.read(url, at: date) else { continue }
      if let previous = sessions[record.sessionID], previous.lastSeen >= record.lastSeen {
        continue
      }
      sessions[record.sessionID] = record
    }
    guard foundLog, logs.isEmpty || !sessions.isEmpty else {
      return .unavailable(.grok, at: date, message: "No readable recent Grok Build turn events")
    }
    return .init(
      status: .init(
        harness: .grok, health: .partial,
        message:
          "Estimated from Grok Build events. Permission prompts only. Quiet turns expire after 3 minutes.",
        checkedAt: date, observesAttention: true,
        scope: "Up to 128 recent local Grok Build sessions",
        activityEstimated: true),
      agents: Array(sessions.values))
  }

  private static func regularFile(_ url: URL) -> URLResourceValues? {
    guard
      let info = try? url.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
      info.isRegularFile == true, info.isSymbolicLink != true
    else { return nil }
    return info
  }

  private struct Summary: Decodable {
    enum CodingKeys: String, CodingKey {
      case info
      case sessionKind = "session_kind"
    }

    struct Info: Decodable { let cwd: String? }
    let info: Info?
    let sessionKind: String?
  }

  private static func summary(in folder: URL) -> Summary? {
    let url = folder.appendingPathComponent("summary.json")
    guard regularFile(url) != nil, let file = try? FileHandle(forReadingFrom: url) else {
      return nil
    }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: 64 * 1024) else { return nil }
    return try? JSONDecoder().decode(Summary.self, from: data)
  }

  private struct Event: Decodable {
    enum CodingKeys: String, CodingKey {
      case ts
      case type
      case phase
      case outcome
      case sessionID = "session_id"
      case sessionRelationship = "session_relationship"
      case schemaVersion = "schema_version"
    }

    let ts: String
    let type: String
    let phase: String?
    let outcome: String?
    let sessionID: String?
    let sessionRelationship: String?
    let schemaVersion: String?
  }

  private static func read(_ url: URL, at date: Date) -> AgentRecord? {
    let folder = url.deletingLastPathComponent()
    let id = folder.lastPathComponent
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    let limit = 64 * 1024
    guard let size = try? file.seekToEnd(),
      (try? file.seek(toOffset: size - min(size, UInt64(limit)))) != nil,
      let tail = try? file.read(upToCount: limit)
    else { return nil }

    let decoder = JSONDecoder()
    let lines = tail.split(separator: 10, omittingEmptySubsequences: false).dropLast()
    // A long turn may have started before the tail. A completed turn stays closed
    // even if a background tool subsequently reports more activity.
    var inTurn = size > UInt64(limit)
    var isChild = false
    var pending = 0
    var state: AgentState?
    var timestamp: String?
    for line in lines.dropFirst(inTurn ? 1 : 0) {
      guard let event = try? decoder.decode(Event.self, from: Data(line)) else { return nil }
      if event.type == "turn_started" {
        guard event.sessionID == id, event.schemaVersion?.hasPrefix("1.") == true else {
          return nil
        }
        isChild = event.sessionRelationship == "subagent"
        inTurn = true
        pending = 0
      }
      guard inTurn else { continue }
      switch event.type {
      case "turn_ended":
        inTurn = false
        switch event.outcome {
        case "completed": state = .finished
        case "error": state = .failed
        case "cancelled", "interrupted": state = .stopped
        default: return nil
        }
      case "permission_requested":
        pending += 1
        state = .needsYou
      case "permission_resolved":
        pending = max(0, pending - 1)
        state = pending > 0 ? .needsYou : .working
      case "phase_changed":
        state = pending > 0 || event.phase == "permission_prompt" ? .needsYou : .working
      case "turn_started", "first_token", "loop_started", "tool_started", "tool_completed":
        state = pending > 0 ? .needsYou : .working
      default: continue
      }
      timestamp = event.ts
    }
    guard let state, let timestamp,
      let time = (try? Date(timestamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
        ?? (try? Date(timestamp, strategy: .iso8601)),
      (-5...lifetime).contains(date.timeIntervalSince(time))
    else { return nil }

    let metadata = summary(in: folder)
    // The shell can write "primary" even for a spawned child. A plain fork or
    // remote restore also has parent_session_id, so use explicit kinds only.
    isChild = isChild || metadata?.sessionKind?.hasPrefix("subagent") == true
    return .init(
      harness: .grok, sessionID: id, title: isChild ? "Grok Build subagent" : "Grok Build session",
      workspace: metadata?.info?.cwd, state: state,
      reason: state == .needsYou ? "Grok Build is waiting for permission." : nil,
      lastSeen: time, isSubagent: isChild)
  }
}
