import Foundation

/// The same keys as `swarmbell --stats`, narrowed to the fields the offline reader needs.
/// Never retain or export the original file, free-form wait reasons or provider metadata.
struct OfflineReport: Codable, Sendable {
  let from: Date
  let to: Date
  let generatedAt: Date
  let timeZoneID: String
  let summary: AnalyticsSummary
  let weekdays: [AnalyticsBucket]

  private static let maximumBytes = 4 * 1024 * 1024
  private static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

  enum ReadError: Error {
    case tooLarge, invalid
  }

  static func week(_ report: AnalyticsReport) throws -> Self {
    try Self(
      from: report.from, to: report.to, generatedAt: report.generatedAt,
      timeZoneID: report.timeZoneID, summary: report.summary, weekdays: report.weekdays
    ).validated()
  }

  static func read(_ url: URL) throws -> Self {
    guard url.isFileURL else { throw ReadError.invalid }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ReadError.invalid }
    guard (info.fileSize ?? 0) <= maximumBytes else { throw ReadError.tooLarge }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var bytes = Data()
    while let chunk = try handle.read(upToCount: maximumBytes + 1 - bytes.count), !chunk.isEmpty {
      bytes.append(chunk)
      guard bytes.count <= maximumBytes else { throw ReadError.tooLarge }
    }
    return try decode(bytes)
  }

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= maximumBytes else { throw ReadError.tooLarge }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Self.self, from: data).validated()
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }

  private func validated() throws -> Self {
    // Allow a day of DST margin on the CLI's 3,660-day maximum and account for
    // timestamps rounded to whole seconds. Bound all numbers used for formatting.
    let interval = to.timeIntervalSince(from)
    let span = summary.requestedSeconds
    let durationRange = 0.0...1e12
    let countRange = 0...1_000_000_000
    guard interval > 0, span > 0, span <= 3_661 * 86_400, abs(interval - span) <= 1,
      timeZoneID.utf8.count <= 128, TimeZone(identifier: timeZoneID) != nil,
      (0...span + 1).contains(summary.observedSeconds),
      (0...1).contains(summary.sourceAvailabilityFraction),
      (0...1).contains(summary.completeCoverageFraction),
      durationRange.contains(summary.workingAgentSeconds),
      durationRange.contains(summary.waitingAgentSeconds),
      durationRange.contains(summary.meanObservedWaitSeconds ?? 0),
      durationRange.contains(summary.p95ObservedWaitSeconds ?? 0),
      (0...1e6).contains(summary.meanActiveAgents),
      countRange.contains(summary.peakActiveAgents),
      countRange.contains(summary.attentionEpisodes),
      countRange.contains(summary.completedEpisodes),
      weekdays.map(\.index) == Array(1...7), weekdays.map(\.label) == Self.dayNames
    else { throw ReadError.invalid }
    for day in weekdays {
      guard (0...span + 1).contains(day.observedSeconds),
        durationRange.contains(day.workingAgentSeconds),
        durationRange.contains(day.waitingAgentSeconds),
        (0...1e6).contains(day.meanActiveAgents),
        countRange.contains(day.peakActiveAgents), countRange.contains(day.attentionEpisodes)
      else { throw ReadError.invalid }
    }
    guard abs(weekdays.reduce(0) { $0 + $1.observedSeconds } - summary.observedSeconds) <= 1,
      abs(weekdays.reduce(0) { $0 + $1.workingAgentSeconds } - summary.workingAgentSeconds) <= 1,
      abs(weekdays.reduce(0) { $0 + $1.waitingAgentSeconds } - summary.waitingAgentSeconds) <= 1
    else { throw ReadError.invalid }
    return self
  }

  /// Only created in response to the explicit example action. Never sent to the live model.
  static func example() -> Self {
    // Observed hours, working minutes, waiting minutes, peak concurrency and requests.
    let days = [
      (8, 680, 24, 4, 6), (9, 945, 75, 5, 10), (7, 420, 18, 3, 3),
      (8, 730, 40, 4, 7), (6, 340, 8, 2, 2), (0, 0, 0, 0, 0), (2, 84, 0, 1, 0),
    ]
    let bins: [AnalyticsBucket] = days.enumerated().map { index, day in
      let observed = Double(day.0 * 3600)
      let work = Double(day.1 * 60)
      let wait = Double(day.2 * 60)
      return .init(
        index: index + 1, label: dayNames[index], workingAgentSeconds: work,
        waitingAgentSeconds: wait, observedSeconds: observed,
        meanActiveAgents: observed > 0 ? (work + wait) / observed : 0,
        peakActiveAgents: day.3, attentionEpisodes: day.4)
    }
    let start = Date(timeIntervalSince1970: 1_796_601_600)  // Monday, 7 December 2026 UTC
    let end = start.addingTimeInterval(7 * 86_400)
    let observed = bins.reduce(0) { $0 + $1.observedSeconds }
    let work = bins.reduce(0) { $0 + $1.workingAgentSeconds }
    let wait = bins.reduce(0) { $0 + $1.waitingAgentSeconds }
    let requests = bins.reduce(0) { $0 + $1.attentionEpisodes }
    let fraction = observed / end.timeIntervalSince(start)
    let summary = AnalyticsSummary(
      observedSeconds: observed, requestedSeconds: end.timeIntervalSince(start),
      workingAgentSeconds: work, waitingAgentSeconds: wait,
      meanActiveAgents: (work + wait) / observed, sourceAvailabilityFraction: fraction,
      completeCoverageFraction: fraction, peakActiveAgents: bins.map(\.peakActiveAgents).max() ?? 0,
      attentionEpisodes: requests, completedEpisodes: requests,
      meanObservedWaitSeconds: wait / Double(requests), p95ObservedWaitSeconds: 900)
    return .init(
      from: start, to: end, generatedAt: end, timeZoneID: "UTC", summary: summary, weekdays: bins)
  }
}
