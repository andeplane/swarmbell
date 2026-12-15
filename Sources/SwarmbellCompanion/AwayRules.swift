import Foundation

/// Only closed vocabularies and opaque, watch-specific tokens cross the Away boundary.
public enum AwayProvider: String, Codable, Sendable {
  case codex, claudeCode, cursor, grok, opencode, pi, gemini, copilot, droid, windsurf
}

public enum AwayState: String, Codable, Sendable {
  case working, needsYou, idle, finished, failed, stopped, unknown

  public var isTerminal: Bool { self == .finished || self == .failed || self == .stopped }
}

public enum AwayCoverage: String, Codable, Sendable {
  case attention, activityOnly, unavailable
}

public struct AwayRun: Codable, Sendable, Hashable {
  public let token: UUID
  public let provider: AwayProvider

  /// Generate an independent token. Never use the provider's session UUID here.
  public init(token: UUID, provider: AwayProvider) {
    self.token = token
    self.provider = provider
  }
}

public struct AwayWatch: Codable, Sendable, Equatable {
  public static let maximumRuns = 32
  public let id: UUID
  public let runs: [AwayRun]
  public let startedAt: Date
  public let expiresAt: Date
  public let delaySeconds: Int
  public let notifyOnEnd: Bool

  public init(
    id: UUID = UUID(), runs: [AwayRun], startedAt: Date, expiresAt: Date,
    delaySeconds: Int = 120, notifyOnEnd: Bool = false
  ) {
    self.id = id
    self.runs = runs
    self.startedAt = startedAt
    self.expiresAt = expiresAt
    self.delaySeconds = delaySeconds
    self.notifyOnEnd = notifyOnEnd
  }

  public enum ValidationError: LocalizedError, Equatable {
    case invalidSelection, upgradeRequired, invalidTiming

    public var errorDescription: String? {
      switch self {
      case .invalidSelection: "Choose between 1 and \(AwayWatch.maximumRuns) different runs."
      case .upgradeRequired: "Unlock Away to follow more than one run at a time."
      case .invalidTiming: "Choose a watch of up to 24 hours and an alert delay of up to one hour."
      }
    }
  }

  public func validate(unlocked: Bool) throws {
    guard (1...Self.maximumRuns).contains(runs.count),
      Set(runs.map(\.token)).count == runs.count
    else { throw ValidationError.invalidSelection }
    guard unlocked || runs.count == 1 else { throw ValidationError.upgradeRequired }
    let duration = expiresAt.timeIntervalSince(startedAt)
    guard duration.isFinite, duration > 0, duration <= 86_400, (0...3_600).contains(delaySeconds)
    else { throw ValidationError.invalidTiming }
  }
}

public struct AwayObservation: Codable, Sendable, Equatable {
  public let run: AwayRun
  public let state: AwayState
  public let coverage: AwayCoverage

  public init(run: AwayRun, state: AwayState, coverage: AwayCoverage) {
    self.run = run
    self.state = state
    self.coverage = coverage
  }
}

public struct AwayRunStatus: Codable, Sendable, Equatable {
  public let run: AwayRun
  public let state: AwayState
  public let coverage: AwayCoverage
  public let changedAt: Date
  public let waitingSince: Date?

  public init(
    run: AwayRun, state: AwayState, coverage: AwayCoverage, changedAt: Date,
    waitingSince: Date? = nil
  ) {
    self.run = run
    self.state = state
    self.coverage = coverage
    self.changedAt = changedAt
    self.waitingSince = waitingSince
  }
}

public struct AwayRecap: Codable, Sendable, Equatable {
  public var requests: Int
  public var resumed: Int
  public var ended: Int

  public init(requests: Int = 0, resumed: Int = 0, ended: Int = 0) {
    self.requests = requests
    self.resumed = resumed
    self.ended = ended
  }
}

public enum AwayAlert: String, Codable, Sendable { case needsYou, ended }

public struct AwaySnapshot: Codable, Sendable, Equatable {
  public let watchID: UUID
  public let updatedAt: Date
  public let expiresAt: Date
  public let runs: [AwayRunStatus]
  public let recap: AwayRecap
  /// A one-shot signal for the sender. Reading a cached snapshot must never send another alert.
  public let alert: AwayAlert?

  public init(
    watchID: UUID, updatedAt: Date, expiresAt: Date, runs: [AwayRunStatus],
    recap: AwayRecap, alert: AwayAlert? = nil
  ) {
    self.watchID = watchID
    self.updatedAt = updatedAt
    self.expiresAt = expiresAt
    self.runs = runs
    self.recap = recap
    self.alert = alert
  }
}

/// Per-watch collector state. Persist locally if needed. Only the snapshot is for delivery.
public struct AwayRules: Codable, Sendable, Equatable {
  public let watch: AwayWatch
  private var updatedAt: Date?
  private var progress: [Progress]
  private var recap = AwayRecap()

  public init(watch: AwayWatch, unlocked: Bool) throws {
    try watch.validate(unlocked: unlocked)
    self.watch = watch
    progress = watch.runs.map {
      Progress(
        status: .init(run: $0, state: .unknown, coverage: .unavailable, changedAt: watch.startedAt))
    }
  }

  /// Supply one fresh poll, omitting stale or missing rows. Use its observation time, never
  /// the time a cached poll was read. A gap breaks the timer just as it does in Mac history.
  public mutating func update(_ observations: [AwayObservation], at date: Date) -> AwaySnapshot? {
    guard date >= watch.startedAt, date < watch.expiresAt else { return nil }
    if let updatedAt, date <= updatedAt { return nil }
    let continuous = updatedAt.map { date.timeIntervalSince($0) <= 15 } ?? false
    updatedAt = date
    let byToken = Dictionary(grouping: observations, by: { $0.run.token })
    var alert: AwayAlert?
    let previousEnded = recap.ended
    for index in progress.indices {
      let run = progress[index].status.run
      let matches = byToken[run.token]
      let row = matches?.count == 1 && matches?.first?.run == run ? matches?.first : nil
      if progress[index].observe(
        row, at: date, continuous: continuous, delay: TimeInterval(watch.delaySeconds),
        recap: &recap)
      {
        alert = .needsYou
      }
    }
    if watch.notifyOnEnd, recap.ended > previousEnded, recap.ended == progress.count {
      alert = .ended
    }
    return .init(
      watchID: watch.id, updatedAt: date, expiresAt: watch.expiresAt,
      runs: progress.map(\.status), recap: recap, alert: alert)
  }

  private struct Progress: Codable, Sendable, Equatable {
    enum Request: String, Codable, Sendable { case none, pending, notified }

    var status: AwayRunStatus
    var request = Request.none
    var ended = false

    /// Completion is latched for this run even when the provider later drops the row or
    /// reuses its session for another turn. Being absent or becoming idle never implies an end.
    mutating func observe(
      _ row: AwayObservation?, at date: Date, continuous: Bool,
      delay: TimeInterval, recap: inout AwayRecap
    ) -> Bool {
      guard !ended else { return false }
      let coverage = row?.coverage ?? .unavailable
      var state = row?.state ?? .unknown
      if coverage == .unavailable || (state == .needsYou && coverage != .attention) {
        state = .unknown
      }

      let previous = status.state
      let changedAt = continuous && previous == state ? status.changedAt : date
      status = .init(
        run: status.run, state: state, coverage: coverage, changedAt: changedAt,
        waitingSince: state == .needsYou ? changedAt : nil)

      if state.isTerminal, continuous, previous == .working || previous == .needsYou {
        ended = true
        recap.ended += 1
      }
      // A coverage gap interrupts the timer, but cannot prove the old request was resolved.
      guard coverage == .attention, state != .unknown else { return false }
      guard state == .needsYou else {
        if continuous, previous == .needsYou, state == .working { recap.resumed += 1 }
        request = .none
        return false
      }
      if request == .none {
        recap.requests += 1
        request = .pending
      }
      guard request == .pending, date.timeIntervalSince(changedAt) >= delay else { return false }
      request = .notified
      return true
    }
  }
}
