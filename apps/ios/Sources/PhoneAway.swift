import CryptoKit
import Foundation
import SwarmbellCompanion
import SwiftUI
import UserNotifications

@MainActor
final class PhoneAway: ObservableObject {
  struct Session: Codable {
    let watch: AwayWatch
    let labels: [String]
    let remote: Bool
  }
  @Published private(set) var session: Session?
  @Published private(set) var latest: AwaySnapshot?
  @Published private(set) var busy = false
  @Published private(set) var message: String?
  @Published private(set) var localBell = 0
  @Published private(set) var hasMailbox = false
  @Published private(set) var needsCleanup = false
  private var credential: SwarmbellPairingCredential?
  private var cloud: AwayCloud?
  private var rules: AwayRules?
  private var ids: [String] = []
  private var refreshing: UUID?
  private var refreshAgain = false
  private var revision = UUID()
  private let savedKey = "away.privateWatch.v1"
  private let mailboxKey = "away.enabledChannel"
  private let pendingStopKey = "away.pendingStop"

  func connected(credential: SwarmbellPairingCredential) {
    guard self.credential?.serverID != credential.serverID else { return }
    self.credential = credential
    cloud = AwayCloud(key: credential.secret, channel: credential.serverID)
    hasMailbox = UserDefaults.standard.string(forKey: mailboxKey) == credential.serverID.uuidString
    if hasMailbox, let data = UserDefaults.standard.data(forKey: savedKey),
      let box = try? AES.GCM.SealedBox(combined: data),
      let opened = try? AES.GCM.open(box, using: cacheKey(credential)),
      let restored = try? JSONDecoder().decode(Session.self, from: opened),
      restored.remote, restored.watch.expiresAt > Date(),
      restored.labels.count == restored.watch.runs.count
    {
      session = restored
    } else {
      UserDefaults.standard.removeObject(forKey: savedKey)
    }
  }

  /// Titles are useful for distinguishing two runs from one tool. They're only retained
  /// locally, encrypted with a dedicated key bound to this phone's Keychain pairing.
  private func cacheKey(_ credential: SwarmbellPairingCredential) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: credential.secret),
      salt: Data(credential.serverID.uuidString.utf8), info: Data("Swarmbell/watch-cache/v1".utf8),
      outputByteCount: 32)
  }

  func forget() {
    if hasMailbox, let old = cloud {
      Task { try? await old.clear() }
    }
    revision = UUID()
    reset()
    UserDefaults.standard.removeObject(forKey: pendingStopKey)
    credential = nil
    cloud = nil
    busy = false
    message = nil
  }

  private func reset() {
    latest = nil
    session = nil
    rules = nil
    ids = []
    refreshing = nil
    refreshAgain = false
    hasMailbox = false
    needsCleanup = false
    UserDefaults.standard.removeObject(forKey: savedKey)
    UserDefaults.standard.removeObject(forKey: mailboxKey)
  }

  private func prepareDelivery(
    client: SwarmbellCompanionClient, cloud: AwayCloud,
    credential: SwarmbellPairingCredential
  ) async throws -> Bool {
    guard AwayCloud.isAvailable, client.supportsAway, !needsCleanup else {
      throw AwayCloudError.unavailable
    }
    let allowed =
      (try? await UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .sound])) == true
    guard self.cloud === cloud, client.supportsAway else { throw AwayCloudError.offline }
    if allowed { UIApplication.shared.registerForRemoteNotifications() }

    // A stop away from home can remove the zone before the next Mac heartbeat. Reconcile
    // that stop over the LAN before recreating the zone, or an old watch could resume.
    let channel = credential.serverID.uuidString
    if UserDefaults.standard.string(forKey: pendingStopKey) == channel {
      try await client.requestAway(AwayRequest())
      guard self.cloud === cloud else { throw AwayCloudError.missingChannel }
      UserDefaults.standard.removeObject(forKey: pendingStopKey)
    }
    // Even a failed subscription can leave a private zone to clean up.
    hasMailbox = true
    UserDefaults.standard.set(channel, forKey: mailboxKey)
    try await cloud.prepareReceiver()
    guard self.cloud === cloud, client.supportsAway else { throw AwayCloudError.offline }
    return allowed
  }

  func start(
    agents: [AgentRecord], hours: Int, delay: Int, onEnd: Bool, remote: Bool,
    model: SwarmbellPhoneModel, purchase: AwayPurchase
  ) async {
    guard session == nil, !busy else { return }
    let selectedIDs = agents.map(\.id)
    guard let credential, let client = model.client, model.isCurrent(at: Date()),
      !selectedIDs.isEmpty, Set(selectedIDs).count == selectedIDs.count
    else {
      message = "Reconnect to the Mac and choose a current run."
      return
    }
    guard purchase.unlocked || selectedIDs.count == 1 else {
      message = AwayWatch.ValidationError.upgradeRequired.localizedDescription
      return
    }
    let intent = revision
    busy = true
    message = nil
    defer { if intent == revision { busy = false } }
    do {
      if remote {
        guard let cloud else { throw AwayCloudError.unavailable }
        _ = try await prepareDelivery(client: client, cloud: cloud, credential: credential)
      }
      guard intent == revision else { return }
      // Permissions and CloudKit setup can take longer than the request validity window.
      // Resolve the entire selection again and start the clock just before sending.
      let now = Date()
      guard model.client === client, let snapshot = model.snapshot, model.isCurrent(at: now),
        abs(now.timeIntervalSince(snapshot.generatedAt)) <= 15,
        !remote || client.supportsAway
      else { throw AwayCloudError.offline }
      let byID = Dictionary(grouping: snapshot.agents, by: \.id)
      var runs: [AwayRun] = []
      var labels: [String] = []
      for id in selectedIDs {
        guard let matches = byID[id], matches.count == 1, let row = matches.first,
          row.freshness == .current, row.state.isActive,
          let provider = snapshot.providers.first(where: { $0.harness == row.harness }),
          provider.health != .unavailable,
          abs(provider.checkedAt.timeIntervalSince(snapshot.generatedAt)) <= 15,
          row.state != .needsYou || provider.observesAttention,
          let kind = AwayProvider(rawValue: row.harness.rawValue)
        else {
          message =
            "A selected run ended or became unavailable. Review the selection and try again."
          return
        }
        runs.append(AwayRun(token: UUID(), provider: kind))
        labels.append(String(row.title.prefix(120)))
      }
      let watch = AwayWatch(
        runs: runs, startedAt: now,
        expiresAt: now.addingTimeInterval(Double(hours) * 3600),
        delaySeconds: delay, notifyOnEnd: onEnd)
      let current = Session(watch: watch, labels: labels, remote: remote)
      let local = try AwayRules(watch: watch, unlocked: purchase.unlocked)
      if remote {
        let cache = try AES.GCM.seal(JSONEncoder().encode(current), using: cacheKey(credential))
        guard let sealed = cache.combined else { throw AwayCloudError.invalidFrame }
        // Retain the stop control even when a start acknowledgement is lost on the network.
        UserDefaults.standard.set(sealed, forKey: savedKey)
        session = current
        try await client.requestAway(AwayRequest(watch: watch, agentIDs: selectedIDs))
      } else {
        session = current
        rules = local
        ids = selectedIDs
        observe(snapshot, at: now)
      }
    } catch {
      guard intent == revision else { return }
      message =
        (session != nil ? "Monitoring was not confirmed. Stop and retry. " : "")
        + error.localizedDescription
    }
  }

  func observe(_ snapshot: MonitorSnapshot, at now: Date = Date()) {
    guard let session, !session.remote, session.watch.expiresAt > now,
      abs(now.timeIntervalSince(snapshot.generatedAt)) <= 15
    else { return }
    let source = Dictionary(grouping: snapshot.agents, by: \.id)
    let observations = zip(session.watch.runs, ids).compactMap { run, id -> AwayObservation? in
      guard let matches = source[id], matches.count == 1, let row = matches.first,
        row.freshness == .current, row.harness.rawValue == run.provider.rawValue,
        let provider = snapshot.providers.first(where: { $0.harness == row.harness }),
        provider.health != .unavailable,
        abs(provider.checkedAt.timeIntervalSince(snapshot.generatedAt)) <= 15,
        let state = AwayState(rawValue: row.state.rawValue)
      else { return nil }
      return .init(
        run: run, state: state,
        coverage: provider.observesAttention ? .attention : .activityOnly)
    }
    if let update = rules?.update(
      observations, at: max(session.watch.startedAt, snapshot.generatedAt))
    {
      latest = update
      if let alert = update.alert {
        localBell += 1
        message =
          alert == .ended ? "All selected turns have ended." : "A watched run needs your input."
      } else if !update.runs.contains(where: { $0.state == .needsYou }) {
        message = nil
      }
    }
  }

  func refresh() async {
    guard !busy, !needsCleanup, let session, session.remote, session.watch.expiresAt > Date(),
      let cloud
    else { return }
    // Allow a newly delivered push to request a second read while a poll is in flight.
    guard refreshing == nil else {
      refreshAgain = true
      return
    }
    let id = session.watch.id
    refreshing = id
    defer { if refreshing == id { refreshing = nil } }
    repeat {
      refreshAgain = false
      do {
        guard let data = try await cloud.fetch() else { throw AwayCloudError.missingChannel }
        guard !busy, !needsCleanup, refreshing == id, self.cloud === cloud,
          session.watch.expiresAt > Date()
        else { return }
        let frame = try JSONDecoder().decode(AwaySnapshot.self, from: data)
        guard frame.watchID == id, frame.runs.map(\.run) == session.watch.runs,
          frame.expiresAt == session.watch.expiresAt,
          frame.updatedAt >= session.watch.startedAt, frame.updatedAt < frame.expiresAt,
          frame.updatedAt >= (latest?.updatedAt ?? .distantPast),
          frame.updatedAt.timeIntervalSinceNow <= 30
        else { throw AwayCloudError.invalidFrame }
        latest = frame
        message = nil
      } catch {
        guard !busy, !needsCleanup, refreshing == id, self.cloud === cloud else { return }
        if latest != nil || message == nil { message = error.localizedDescription }
      }
    } while refreshAgain && session.watch.expiresAt > Date()
  }

  func test(client: SwarmbellCompanionClient?) async {
    guard !busy, session == nil else { return }
    guard let credential, let client, client.supportsAway, let cloud else {
      message = "Reconnect to your Mac to test iCloud delivery."
      return
    }
    let intent = revision
    busy = true
    message = nil
    defer { if intent == revision { busy = false } }
    do {
      let allowed = try await prepareDelivery(client: client, cloud: cloud, credential: credential)
      let challenge = AwayRequest(sendingTest: true)
      try await client.requestAway(challenge)
      guard intent == revision else { return }
      guard try await cloud.fetch() == Data(challenge.id.uuidString.utf8) else {
        throw AwayCloudError.invalidFrame
      }
      guard intent == revision else { return }
      message =
        allowed
        ? "Encrypted update received. Check for a test notification before you leave."
        : "Encrypted update received. Enable notifications in Settings if you want alerts."
    } catch {
      if intent == revision { message = error.localizedDescription }
    }
  }

  func stop(client: SwarmbellCompanionClient?) async {
    guard !busy else { return }
    let intent = revision
    busy = true
    defer { if intent == revision { busy = false } }
    message = nil
    if hasMailbox, session?.remote != false, let cloud, let credential {
      do {
        UserDefaults.standard.set(credential.serverID.uuidString, forKey: pendingStopKey)
        if let client, client.supportsAway {
          do {
            try await client.requestAway(AwayRequest())
            guard intent == revision else { return }
            UserDefaults.standard.removeObject(forKey: pendingStopKey)
          } catch {
            // If disconnected, delete the mailbox now and reconcile locally next time.
            guard intent == revision else { return }
          }
        }
        try await cloud.clear()
      } catch {
        guard intent == revision else { return }
        needsCleanup = true
        message = "Couldn’t verify removal. Retry when online or turn off Away on the Mac."
        return
      }
      guard intent == revision else { return }
      self.cloud = AwayCloud(key: credential.secret, channel: credential.serverID)
    }
    if session?.remote == false {
      session = nil
      rules = nil
      latest = nil
      ids = []
    } else {
      reset()
    }
  }
}
