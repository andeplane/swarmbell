import Foundation

/// Pi writes messages, not a continuous liveness signal. Use the most recent
/// message in each session and expire quiet work after three minutes.
public struct PiProvider: AgentProvider {
  public let harness = Harness.pi
  private let directory: URL

  public static var defaultSessionsDirectory: URL {
    let env = ProcessInfo.processInfo.environment
    if let sessions = env["PI_CODING_AGENT_SESSION_DIR"], sessions.hasPrefix("/") {
      return URL(fileURLWithPath: sessions, isDirectory: true)
    }
    if let agent = env["PI_CODING_AGENT_DIR"], agent.hasPrefix("/") {
      return URL(fileURLWithPath: agent, isDirectory: true).appendingPathComponent("sessions")
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".pi/agent/sessions")
  }

  public static var isConfigured: Bool {
    (try? defaultSessionsDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }

  public init(directory: URL = PiProvider.defaultSessionsDirectory) {
    self.directory = directory
  }

  public func poll(at date: Date) async -> ProviderSnapshot {
    let keys: Set<URLResourceKey> = [
      .contentModificationDateKey, .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
    guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
      FileManager.default.isReadableFile(atPath: directory.path),
      let files = FileManager.default.enumerator(
        at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
    else { return .unavailable(.pi, at: date, message: "Pi sessions unavailable") }

    var candidates: [(URL, Date)] = []
    for case let url as URL in files.prefix(8192) {
      guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true
      else { continue }
      if info.isDirectory == true {
        if files.level >= 2 { files.skipDescendants() }
        continue
      }
      guard info.isRegularFile == true, url.pathExtension == "jsonl",
        let modified = info.contentModificationDate, date.timeIntervalSince(modified) <= 180
      else { continue }
      candidates.append((url, modified))
    }

    var sessions: [String: AgentRecord] = [:]
    for (url, _) in candidates.sorted(by: { $0.1 > $1.1 }).prefix(128) {
      guard let record = Self.read(url, at: date) else { continue }
      if let previous = sessions[record.sessionID], previous.lastSeen >= record.lastSeen {
        continue
      }
      sessions[record.sessionID] = record
    }
    return .init(
      status: .init(
        harness: .pi, health: .partial,
        message:
          "Estimated from Pi messages in the last 3 minutes. No approvals or subagent labels.",
        checkedAt: date, observesAttention: false, scope: "Up to 128 recent local Pi sessions",
        activityEstimated: true),
      agents: Array(sessions.values))
  }

  private struct Header: Decodable {
    let type: String
    let id: String
    let cwd: String?
  }

  private struct Entry: Decodable {
    struct Message: Decodable {
      let role: String
      let stopReason: String?
    }
    let type: String
    let timestamp: String
    let message: Message?
  }

  private static func read(_ url: URL, at date: Date) -> AgentRecord? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    let decoder = JSONDecoder()
    let limit = 128 * 1024
    guard let head = try? file.read(upToCount: 8192),
      let newline = head.firstIndex(of: 10),
      let header = try? decoder.decode(Header.self, from: head[..<newline]),
      header.type == "session", (1...256).contains(header.id.utf8.count),
      let size = try? file.seekToEnd(),
      (try? file.seek(toOffset: size - min(size, UInt64(limit)))) != nil,
      let tail = try? file.read(upToCount: limit)
    else { return nil }
    let lines = tail.split(separator: 10, omittingEmptySubsequences: false).dropLast()
    for line in lines.dropFirst(size > UInt64(limit) ? 1 : 0).reversed() where !line.isEmpty {
      guard let entry = try? decoder.decode(Entry.self, from: line) else { return nil }
      guard entry.type == "message", let message = entry.message else { continue }
      let state: AgentState
      switch message.role {
      case "user", "toolResult": state = .working
      case "assistant":
        switch message.stopReason {
        case "toolUse": state = .working
        case "stop", "length": state = .finished
        case "aborted": state = .stopped
        case "error": state = .failed
        default: state = .unknown
        }
      default: continue
      }
      guard
        let time =
          (try? Date(entry.timestamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(entry.timestamp, strategy: .iso8601)),
        (-5...180).contains(date.timeIntervalSince(time))
      else { return nil }
      // Pi also sets parentSession on a normal fork or clone.
      return .init(
        harness: .pi, sessionID: header.id, title: "Pi session", workspace: header.cwd,
        state: state, lastSeen: time)
    }
    return nil
  }
}
