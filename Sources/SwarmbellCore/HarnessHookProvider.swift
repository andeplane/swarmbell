import CryptoKit
import Darwin
import Foundation

/// A hook only publishes allowlisted state. One private file per session bounds
/// disk usage independently of the number of tool calls in a turn.
public struct HarnessHookProvider: AgentProvider {
  public let harness: Harness
  let directory: URL
  static let retention: TimeInterval = 86_400
  public static var supported: [Harness] {
    Harness.allCases.filter { !HarnessHookEvent.events(for: $0).isEmpty }
  }
  public static func defaultDirectory(for harness: Harness) -> URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/AgentBeacon/observers")
      .appendingPathComponent(harness.rawValue, isDirectory: true)
  }

  public init(_ harness: Harness, directory: URL? = nil) {
    self.harness = harness
    self.directory = directory ?? Self.defaultDirectory(for: harness)
  }

  public var isConfigured: Bool {
    FileManager.default.fileExists(atPath: directory.appendingPathComponent(".observer-ready").path)
  }

  private struct Event: Codable {
    var session: String
    var workspace: String?
    var child: Bool
    var state: AgentState
    var reason: String?
    var seen: Date
    var changed: Date
    var execution: String?

    var fileName: String {
      SHA256.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }
  }

  private func read(_ file: URL) throws -> Event {
    let attributes = try file.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ])
    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
      let size = attributes.fileSize, size <= 65_536
    else { throw SwarmbellError("Invalid observer record") }
    let event = try JSONDecoder().decode(Event.self, from: Data(contentsOf: file))
    guard event.fileName == file.lastPathComponent else {
      throw SwarmbellError("Unexpected session file")
    }
    return event
  }

  // Serialize the short read/replace operation so a concurrent finish cannot
  // be undone by an older tool hook. No lock is held while a tool runs.
  private func locked<T>(_ operation: () throws -> T) throws -> T {
    let fd = Darwin.open(
      directory.appendingPathComponent(".event-lock").path,
      O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw SwarmbellError("Cannot open observer directory") }
    defer { Darwin.close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw SwarmbellError("Cannot lock observer state") }
    return try operation()
  }

  public func receive(_ data: Data, event: String, at date: Date = Date()) throws {
    guard let row = try HarnessHookEvent.decode(data, harness: harness, event: event, at: date)
    else { return }
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    struct Turn: Decodable {
      enum CodingKeys: String, CodingKey {
        case executionId = "execution_id"
      }
      let executionId: String?
    }
    let turn =
      harness == .windsurf ? (try? JSONDecoder().decode(Turn.self, from: data))?.executionId : nil
    var latest = Event(
      session: row.sessionID, workspace: row.workspace, child: row.isSubagent,
      state: row.state, reason: row.reason, seen: date, changed: date,
      execution: turn.flatMap { $0.utf8.count <= 256 ? $0 : nil })
    let file = directory.appendingPathComponent(latest.fileName)
    try locked {
      if let old = try? read(file), date.timeIntervalSince(old.seen) <= Self.retention {
        guard old.seen <= date else { return }
        if event == "post_cascade_response", let prior = old.execution, let turn, prior != turn {
          return
        }
        if event != "pre_user_prompt" { latest.execution = latest.execution ?? old.execution }
        latest.child = latest.child || old.child
        latest.workspace = latest.workspace ?? old.workspace
        if old.state == latest.state && old.reason == latest.reason
          && date.timeIntervalSince(old.seen) <= 180
        {
          latest.changed = old.changed
        }
      }
      try JSONEncoder().encode(latest).write(to: file, options: .atomic)
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
  }

  public func poll(at date: Date) async -> ProviderSnapshot {
    let manager = FileManager.default
    guard
      let files = try? manager.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.fileSizeKey],
        options: .skipsHiddenFiles)
    else { return .unavailable(harness, at: date, message: "Observer directory unavailable") }
    var rows: [AgentRecord] = []
    var malformed = 0
    for file in files where file.pathExtension == "json" {
      guard let item = try? read(file), item.seen <= date.addingTimeInterval(5) else {
        malformed += 1
        continue
      }
      let age = date.timeIntervalSince(item.seen)
      if age > Self.retention {
        try? locked {
          if try read(file).seen == item.seen { try manager.removeItem(at: file) }
        }
        continue
      }
      let stale = item.state.isActive && age > 180
      let shortID = item.session.components(separatedBy: ":agent:").last ?? item.session
      rows.append(
        .init(
          harness: harness, sessionID: item.session, title: "Session \(shortID.prefix(8))",
          workspace: item.workspace, state: item.state,
          reason: stale ? "No event in the last three minutes" : item.reason,
          lastSeen: item.seen, changedAt: item.changed, freshness: stale ? .stale : .current,
          isSubagent: item.child))
    }
    guard !rows.isEmpty else {
      return .unavailable(
        harness, at: date,
        message: malformed > 0 ? "No readable observer records" : "Waiting for a lifecycle event")
    }
    if harness == .copilot {
      let parents = Dictionary(
        uniqueKeysWithValues: rows.filter { !$0.isSubagent }.map { ($0.sessionID, $0) })
      for i in rows.indices where rows[i].isSubagent && rows[i].state.isActive {
        let parent = rows[i].sessionID.components(separatedBy: ":agent:")[0]
        if let root = parents[parent], !root.state.isActive || rows[i].lastSeen < root.changedAt {
          rows[i].freshness = .stale
        }
      }
    }
    let attention = harness == .gemini || harness == .droid
    let detail =
      attention ? "Some requests for input are visible." : "Requests for input are unavailable."
    return .init(
      status: .init(
        harness: harness, health: .partial,
        message: "Activity from local hooks. \(detail) Quiet sessions expire after three minutes."
          + (malformed > 0 ? " \(malformed) unreadable records." : ""),
        checkedAt: date, observesAttention: attention, scope: "Sessions emitting configured hooks"),
      agents: rows)
  }
}
