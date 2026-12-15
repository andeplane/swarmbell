import Foundation
import Testing

@testable import SwarmbellCompanion

private func instant(_ offset: TimeInterval) -> Date {
  Date(timeIntervalSince1970: 1_800_000_000 + offset)
}

private let first = AwayRun(token: UUID(), provider: .claudeCode)
private let second = AwayRun(token: UUID(), provider: .codex)

private func watch(
  _ runs: [AwayRun] = [first], delay: Int = 120, end: Bool = false, duration: TimeInterval = 3_600
) -> AwayWatch {
  AwayWatch(
    runs: runs, startedAt: instant(0), expiresAt: instant(duration), delaySeconds: delay,
    notifyOnEnd: end)
}

private func row(
  _ state: AwayState, _ run: AwayRun = first, _ coverage: AwayCoverage = .attention
) -> AwayObservation {
  .init(run: run, state: state, coverage: coverage)
}

@Test func watchValidatesFreeLimitDistinctTokensDurationAndDelay() throws {
  try watch().validate(unlocked: false)
  #expect(throws: AwayWatch.ValidationError.upgradeRequired) {
    try watch([first, second]).validate(unlocked: false)
  }
  let many = (0..<AwayWatch.maximumRuns).map { _ in AwayRun(token: UUID(), provider: .pi) }
  try watch(many, delay: 3_600, duration: 86_400).validate(unlocked: true)
  let invalidSelections: [[AwayRun]] = [
    [], [first, first], [first, .init(token: first.token, provider: .cursor)], many + [first],
  ]
  for runs in invalidSelections {
    #expect(throws: AwayWatch.ValidationError.invalidSelection) {
      try watch(runs).validate(unlocked: true)
    }
  }
  for configuration in [
    watch(duration: .nan), watch(duration: .infinity), watch(duration: 0), watch(duration: -1),
    watch(duration: 86_401), watch(delay: -1), watch(delay: 3_601),
  ] {
    #expect(throws: AwayWatch.ValidationError.invalidTiming) {
      _ = try AwayRules(watch: configuration, unlocked: true)
    }
  }
}

@Test func defaultDelayGroupsRequestsAndRearmsOnlyAfterResolution() throws {
  let configuration = AwayWatch(
    runs: [first, second], startedAt: instant(0), expiresAt: instant(3_600))
  var rules = try AwayRules(watch: configuration, unlocked: true)
  let waiting = [row(.needsYou, second), row(.needsYou)]
  for offset in stride(from: 0.0, to: 120, by: 5) {
    let frame = rules.update(waiting, at: instant(offset))
    #expect(frame?.alert == nil)
  }
  let alert = rules.update(waiting, at: instant(120))
  #expect(alert?.watchID == configuration.id)
  #expect(alert?.alert == .needsYou)
  #expect(alert?.runs.map(\.run) == [first, second])
  #expect(alert?.runs.first?.waitingSince == instant(0))
  #expect(alert?.recap == AwayRecap(requests: 2))

  let saved = try JSONEncoder().encode(rules)
  rules = try JSONDecoder().decode(AwayRules.self, from: saved)
  let same = rules.update(waiting, at: instant(125))
  #expect(same?.alert == nil)
  let resumed = rules.update([row(.working), row(.needsYou, second)], at: instant(130))
  #expect(resumed?.recap == AwayRecap(requests: 2, resumed: 1))
  #expect(resumed?.runs.first?.waitingSince == nil)
  for offset in stride(from: 135.0, to: 255, by: 15) {
    let frame = rules.update(waiting, at: instant(offset))
    #expect(frame?.alert == nil)
  }
  let next = rules.update(waiting, at: instant(255))
  #expect(next?.alert == .needsYou)
  #expect(next?.recap == AwayRecap(requests: 3, resumed: 1))
}

@Test func temporaryWaitResolvesSilentlyAndUnselectedRowsAreIgnored() throws {
  var rules = try AwayRules(watch: watch(delay: 10), unlocked: false)
  _ = rules.update([row(.needsYou)], at: instant(0))
  for offset in [5.0, 10, 15] {
    let frame = rules.update([row(.working), row(.needsYou, second)], at: instant(offset))
    #expect(frame?.runs.count == 1)
    #expect(frame?.alert == nil)
    #expect(frame?.recap == AwayRecap(requests: 1, resumed: 1))
  }
}

@Test func unsupportedAmbiguousAndMissingRowsBreakTimingWithoutRearming() throws {
  let mismatch = AwayRun(token: first.token, provider: .cursor)
  let interruptions: [[AwayObservation]] = [
    [], [row(.needsYou, first, .unavailable)], [row(.needsYou, first, .activityOnly)],
    [row(.needsYou), row(.working)], [row(.unknown)], [row(.needsYou, mismatch)],
  ]
  for interruption in interruptions {
    var rules = try AwayRules(watch: watch(delay: 10), unlocked: false)
    _ = rules.update([row(.needsYou)], at: instant(0))
    let lost = rules.update(interruption, at: instant(10))
    #expect(lost?.runs.first?.state == .unknown)
    #expect(lost?.alert == nil)
    let back = rules.update([row(.needsYou)], at: instant(15))
    #expect(back?.runs.first?.waitingSince == instant(15))
    #expect(back?.alert == nil)
    let trigger = rules.update([row(.needsYou)], at: instant(25))
    #expect(trigger?.alert == .needsYou)
    _ = rules.update(interruption, at: instant(30))
    _ = rules.update([row(.needsYou)], at: instant(35))
    let repeated = rules.update([row(.needsYou)], at: instant(45))
    #expect(repeated?.alert == nil)
    #expect(repeated?.recap == AwayRecap(requests: 1))
  }
}

@Test func sleepBreaksContinuityAndExpiredOrReplayedPollsCannotTrigger() throws {
  var rules = try AwayRules(watch: watch(delay: 10, duration: 100), unlocked: false)
  let early = rules.update([row(.needsYou)], at: instant(-1))
  #expect(early == nil)
  _ = rules.update([row(.needsYou)], at: instant(0))
  let woke = rules.update([row(.needsYou)], at: instant(50))
  #expect(woke?.alert == nil)
  #expect(woke?.runs.first?.waitingSince == instant(50))
  for offset in [49.0, 50] {
    let rejected = rules.update([row(.working)], at: instant(offset))
    #expect(rejected == nil)
  }
  let fresh = rules.update([row(.needsYou)], at: instant(60))
  #expect(fresh?.alert == .needsYou)
  let later = rules.update([row(.needsYou)], at: instant(90))
  #expect(later?.alert == nil)
  let expired = rules.update([row(.needsYou)], at: instant(100))
  #expect(expired == nil)
}

@Test func groupEndRequiresEveryExplicitTerminalAndFiresOnce() throws {
  for terminal in [AwayState.finished, .failed, .stopped] {
    var rules = try AwayRules(watch: watch([first, second], end: true), unlocked: true)
    _ = rules.update([row(.working), row(.working, second)], at: instant(0))
    let partial = rules.update([row(terminal), row(.working, second)], at: instant(5))
    #expect(partial?.alert == nil)
    #expect(partial?.recap.ended == 1)
    let done = rules.update([row(.finished, second, .activityOnly)], at: instant(10))
    #expect(done?.alert == .ended)
    #expect(done?.recap.ended == 2)
    #expect(done?.runs.first?.state == terminal)
    let nextTurn = rules.update([row(.working), row(.working, second)], at: instant(15))
    #expect(nextTurn?.alert == nil)
    #expect(nextTurn?.runs == done?.runs)
  }
}

@Test func unknownIdleOrUnobservedCompletionDoesNotTriggerGroupEnd() throws {
  let gaps: [[AwayObservation]] = [
    [], [row(.unknown)], [row(.idle)], [row(.finished, first, .unavailable)],
  ]
  for middle in gaps {
    var rules = try AwayRules(watch: watch(end: true), unlocked: false)
    _ = rules.update([row(.working)], at: instant(0))
    let gap = rules.update(middle, at: instant(5))
    #expect(gap?.alert == nil)
    let after = rules.update([row(.finished)], at: instant(10))
    #expect(after?.alert == nil)
    #expect(after?.recap.ended == 0)
  }
  var rules = try AwayRules(watch: watch(end: true), unlocked: false)
  _ = rules.update([row(.working)], at: instant(0))
  let missed = rules.update([row(.finished)], at: instant(16))
  #expect(missed?.alert == nil)
  var quiet = try AwayRules(watch: watch(), unlocked: false)
  _ = quiet.update([row(.working)], at: instant(0))
  let end = quiet.update([row(.finished)], at: instant(5))
  #expect(end?.recap.ended == 1)
  #expect(end?.alert == nil)
}

@Test func awayWireUsesOnlyOpaqueTokensAndAllowlistedObservations() throws {
  var rules = try AwayRules(watch: watch(delay: 0), unlocked: false)
  let value = rules.update([row(.needsYou)], at: instant(0))
  let frame = try #require(value)
  let encoded = try JSONEncoder().encode(frame)
  let decoded = try JSONDecoder().decode(AwaySnapshot.self, from: encoded)
  #expect(decoded == frame)
  #expect(frame.alert == .needsYou)
  let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
  #expect(Set(object.keys) == ["watchID", "updatedAt", "expiresAt", "runs", "recap", "alert"])
  let statuses = try #require(object["runs"] as? [[String: Any]])
  let status = try #require(statuses.first)
  #expect(Set(status.keys) == ["run", "state", "coverage", "changedAt", "waitingSince"])
  let run = try #require(status["run"] as? [String: Any])
  #expect(Set(run.keys) == ["token", "provider"])
  let json = try #require(String(data: encoded, encoding: .utf8))
  let invalid = json.replacingOccurrences(of: "claudeCode", with: "private-title")
  #expect(throws: DecodingError.self) {
    _ = try JSONDecoder().decode(AwaySnapshot.self, from: Data(invalid.utf8))
  }
}
