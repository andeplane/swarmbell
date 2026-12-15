import Foundation
import SwarmbellCompanion
import Testing

@testable import SwarmbellApp
@testable import SwarmbellCore

private let epoch = Date(timeIntervalSinceReferenceDate: 700_000_000)
private let selectedID = "local:claudeCode:private-session"
private let selectedRun = AwayRun(token: UUID(), provider: .claudeCode)
private let selection = AwayWatch(
  runs: [selectedRun], startedAt: epoch, expiresAt: epoch.addingTimeInterval(600),
  delaySeconds: 5, notifyOnEnd: true)

private func sample(
  _ seconds: TimeInterval, _ state: AgentState = .working,
  attention: Bool = true, freshness: Freshness = .current, health: SourceHealth = .healthy
) -> MonitorSnapshot {
  let date = epoch.addingTimeInterval(seconds)
  let current = freshness == .current && health != .unavailable
  return MonitorSnapshot(
    generatedAt: date,
    counts: Counts(
      active: current && state.isActive ? 1 : 0, needsYou: current && state == .needsYou ? 1 : 0,
      working: current && state == .working ? 1 : 0, uncertain: current ? 0 : 1,
      incomplete: !current || !attention),
    providers: [
      ProviderStatus(
        harness: .claudeCode, health: health, message: "private-message", checkedAt: date,
        observesAttention: attention)
    ],
    agents: [
      AgentRecord(
        harness: .claudeCode, sessionID: "private-session", title: "private-title",
        workspace: "private-workspace", state: state, reason: "private-reason",
        lastSeen: date, freshness: freshness)
    ])
}

@Test func macAcceptsOnlyFreshSelectedRunsAndNeverPublishesRawIdentifiers() throws {
  let tick = sample(0)
  let initial = try AwayPublication(
    watch: selection, agentIDs: [selectedID], source: tick, now: epoch)
  let encoded = try JSONEncoder().encode(initial.latest)
  #expect(!String(decoding: encoded, as: UTF8.self).contains("private-"))
  #expect(initial.latest.runs.first?.run == selectedRun)
  let activity = try AwayPublication(
    watch: selection, agentIDs: [selectedID], source: sample(0, attention: false), now: epoch)
  #expect(activity.latest.runs.first?.coverage == .activityOnly)
  var mismatched = tick
  mismatched.providers[0].checkedAt = epoch.addingTimeInterval(-60)
  for invalid in [
    sample(-16), sample(0, .finished), sample(0, freshness: .stale),
    sample(0, health: .unavailable), sample(0, .needsYou, attention: false), mismatched,
  ] {
    #expect(throws: AwayWatch.ValidationError.invalidSelection) {
      try AwayPublication(watch: selection, agentIDs: [selectedID], source: invalid, now: epoch)
    }
  }
  #expect(throws: AwayWatch.ValidationError.invalidSelection) {
    try AwayPublication(watch: selection, agentIDs: ["missing"], source: tick, now: epoch)
  }
  let wrongProvider = AwayWatch(
    runs: [AwayRun(token: UUID(), provider: .codex)], startedAt: epoch,
    expiresAt: epoch.addingTimeInterval(60))
  #expect(throws: AwayWatch.ValidationError.invalidSelection) {
    try AwayPublication(watch: wrongProvider, agentIDs: [selectedID], source: tick, now: epoch)
  }
  #expect(throws: AwayCloudError.clockSkew) {
    try AwayPublication(
      watch: selection, agentIDs: [selectedID], source: tick,
      now: epoch.addingTimeInterval(40))
  }
}

@Test func macCoalescesUnchangedUpdatesAndSuppressesExpiredOrResolvedAlerts() throws {
  var publication = try AwayPublication(
    watch: selection, agentIDs: [selectedID], source: sample(0), now: epoch)
  publication.sent(publication.latest)
  for offset in stride(from: 5.0, through: 60.0, by: 5) {
    let now = epoch.addingTimeInterval(offset)
    publication.update(sample(offset), now: now)
    #expect(publication.due(at: now) == (offset == 60))
  }
  publication.sent(publication.latest)
  publication.update(sample(65, .needsYou), now: epoch.addingTimeInterval(65))
  #expect(publication.due(at: epoch.addingTimeInterval(65)))
  #expect(!publication.needsAlert)
  let inFlight = publication.latest
  publication.update(sample(70, .needsYou), now: epoch.addingTimeInterval(70))
  publication.sent(inFlight)
  #expect(publication.needsAlert)
  publication.failed(at: epoch.addingTimeInterval(70))
  #expect(!publication.due(at: epoch.addingTimeInterval(74)))
  publication.update(sample(75, .working), now: epoch.addingTimeInterval(75))
  #expect(!publication.needsAlert)
  #expect(publication.due(at: epoch.addingTimeInterval(75)))
  publication.update(sample(80, .finished), now: epoch.addingTimeInterval(80))
  publication.failed(at: epoch.addingTimeInterval(80))
  publication.update(sample(85, freshness: .missing), now: epoch.addingTimeInterval(85))
  #expect(publication.needsAlert)
  #expect(!publication.due(at: epoch.addingTimeInterval(85)))
  publication.update(sample(90, freshness: .missing), now: epoch.addingTimeInterval(90))
  #expect(publication.due(at: epoch.addingTimeInterval(90)))
  publication.sent(publication.latest)
  #expect(!publication.needsAlert)
  #expect(!publication.due(at: selection.expiresAt))
}

@Test func macDropsOnlyTheResolvedRunsPendingAlert() throws {
  let second = AwayRun(token: UUID(), provider: .claudeCode)
  let watch = AwayWatch(
    runs: [selectedRun, second], startedAt: epoch, expiresAt: selection.expiresAt, delaySeconds: 0)
  func pair(_ seconds: TimeInterval, _ state: AgentState) -> MonitorSnapshot {
    var tick = sample(seconds, .needsYou)
    var other = tick.agents[0]
    other.sessionID = "second"
    other.state = state
    tick.agents.append(other)
    return tick
  }
  let initial = pair(0, .working)
  var publication = try AwayPublication(
    watch: watch, agentIDs: initial.agents.map(\.id), source: initial, now: epoch)
  #expect(publication.needsAlert)
  publication.sent(publication.latest)
  publication.update(pair(5, .needsYou), now: epoch.addingTimeInterval(5))
  #expect(publication.needsAlert)
  publication.failed(at: epoch.addingTimeInterval(5))
  publication.update(pair(10, .working), now: epoch.addingTimeInterval(10))
  #expect(publication.latest.runs.first?.state == .needsYou)
  #expect(!publication.needsAlert)
}

private actor TestMailbox: AwayPublishing {
  var messages: [Data] = []
  var notifications: [Bool] = []
  var clearCount = 0
  private let failPublish: Bool
  private let failClear: Bool

  init(failPublish: Bool = false, failClear: Bool = false) {
    self.failPublish = failPublish
    self.failClear = failClear
  }

  func publish(_ plaintext: Data, notify: Bool) async throws {
    messages.append(plaintext)
    notifications.append(notify)
    if failPublish { throw AwayCloudError.offline }
  }

  func clear() async throws {
    clearCount += 1
    if failClear { throw AwayCloudError.offline }
  }
}

@MainActor @Test func macRequiresOptInAndFreshPairingsAndClearsFailedWrites() async throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let failed = TestMailbox(failPublish: true)
  let active = TestMailbox(failClear: true)
  let test = TestMailbox()
  var mailboxes = [failed, active, test].makeIterator()
  let publisher = AwayPublisher(defaults: defaults, available: true) { _ in
    mailboxes.next() ?? TestMailbox()
  }
  let key = try SwarmbellPairingCredential.generate()
  let server = SwarmbellCompanionServer(credential: key)
  publisher.configure(server: server, credential: key, legacy: false)
  #expect(server.onAwayRequest == nil)
  publisher.setEnabled(true)
  let send = try #require(server.onAwayRequest)

  let legacyKey = try SwarmbellPairingCredential.generate()
  let legacy = SwarmbellCompanionServer(credential: legacyKey)
  publisher.configure(server: legacy, credential: legacyKey, legacy: true)
  #expect(legacy.onAwayRequest == nil)
  let unsigned = AwayPublisher(defaults: defaults, available: false) { _ in TestMailbox() }
  unsigned.setEnabled(true)
  #expect(!unsigned.enabled)

  let now = Date()
  publisher.publish(sample(now.timeIntervalSince(epoch)))
  let watch = AwayWatch(runs: [selectedRun], startedAt: now, expiresAt: now.addingTimeInterval(600))
  let start = AwayRequest(watch: watch, agentIDs: [selectedID])
  do {
    try await send(start)
    Issue.record("An unsuccessful first write must not start a watch.")
  } catch {
    #expect(error as? AwayCloudError == .offline)
  }
  #expect(await failed.clearCount == 1)
  try await send(start)
  let messages = await active.messages
  let first = try JSONDecoder().decode(AwaySnapshot.self, from: #require(messages.first))
  #expect(first.watchID == watch.id)
  #expect(await active.notifications == [false])
  do {
    try await send(AwayRequest())
    Issue.record("A failed stop must surface the cleanup error.")
  } catch {
    #expect(error as? AwayCloudError == .offline)
  }
  #expect(await active.clearCount == 1)
  #expect(publisher.cleanupWarning != nil)
  // Even when the zone could not be removed, the watch has been dropped locally.
  let challenge = AwayRequest(sendingTest: true)
  try await send(challenge)
  #expect(await test.messages == [Data(challenge.id.uuidString.utf8)])
  #expect(await test.notifications == [true])
  try await send(AwayRequest())
  #expect(await test.clearCount == 1)
  #expect(publisher.cleanupWarning == nil)
  publisher.setEnabled(false)
  #expect(server.onAwayRequest == nil)
  publisher.setEnabled(true)
  #expect(server.onAwayRequest != nil)
  publisher.revoke(serverID: key.serverID)
  #expect(server.onAwayRequest == nil)
}
