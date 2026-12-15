import Foundation
import SwarmbellCompanion
import SwarmbellCore
import SwiftUI

/// Local identifiers never enter the encoded snapshot. A monitor tick can only contribute
/// to a watched row if both its original identifier and its provider still match.
struct AwayPublication {
  private let agentIDs: [String]
  private var rules: AwayRules
  private(set) var latest: AwaySnapshot
  private var delivered: AwaySnapshot?
  private var pendingRequests: [AwayRun: Date] = [:]
  private var pendingEnd = false
  private var retryAfter = Date.distantPast
  private var retryDelay: TimeInterval = 5

  init(watch: AwayWatch, agentIDs: [String], source: MonitorSnapshot, now: Date) throws {
    // The phone checks its StoreKit entitlement. The Mac enforces the protocol bounds.
    var rules = try AwayRules(watch: watch, unlocked: true)
    guard abs(watch.startedAt.timeIntervalSince(now)) <= 30, watch.expiresAt > now else {
      throw AwayCloudError.clockSkew
    }
    let rows = Self.project(source, runs: watch.runs, ids: agentIDs, now: now)
    guard agentIDs.count == watch.runs.count, Set(agentIDs).count == agentIDs.count,
      rows.count == watch.runs.count,
      rows.allSatisfy({
        $0.state == .working || ($0.state == .needsYou && $0.coverage == .attention)
      }),
      let first = rules.update(rows, at: max(watch.startedAt, source.generatedAt))
    else { throw AwayWatch.ValidationError.invalidSelection }
    self.agentIDs = agentIDs
    self.rules = rules
    latest = first
    if first.alert == .needsYou {
      for row in first.runs where row.waitingSince != nil {
        pendingRequests[row.run] = first.updatedAt
      }
    }
  }

  private static func project(
    _ source: MonitorSnapshot, runs: [AwayRun], ids: [String], now: Date
  ) -> [AwayObservation] {
    guard (-2...15).contains(now.timeIntervalSince(source.generatedAt)) else { return [] }
    let agents = Dictionary(grouping: source.agents, by: \.id)
    return zip(runs, ids).compactMap { run, id in
      guard let matches = agents[id], matches.count == 1, let row = matches.first,
        row.freshness == .current, row.harness.rawValue == run.provider.rawValue,
        let state = AwayState(rawValue: row.state.rawValue),
        let provider = source.providers.first(where: { $0.harness == row.harness }),
        provider.health != .unavailable,
        abs(provider.checkedAt.timeIntervalSince(source.generatedAt)) <= 15
      else { return nil }
      return AwayObservation(
        run: run, state: state, coverage: provider.observesAttention ? .attention : .activityOnly)
    }
  }

  mutating func update(_ source: MonitorSnapshot, now: Date) {
    let rows = Self.project(source, runs: rules.watch.runs, ids: agentIDs, now: now)
    guard let next = rules.update(rows, at: source.generatedAt) else { return }
    // If an update fails, retain each unsent pulse only for the matching continuous
    // wait. A different, already-reported wait must never keep a stale pulse alive.
    for (old, row) in zip(latest.runs, next.runs) {
      if row.waitingSince != old.waitingSince { pendingRequests[row.run] = nil }
      guard next.alert == .needsYou, let since = row.waitingSince else { continue }
      let threshold = since.addingTimeInterval(Double(rules.watch.delaySeconds))
      if threshold > latest.updatedAt, threshold <= next.updatedAt {
        pendingRequests[row.run] = next.updatedAt
      }
    }
    if next.alert == .ended { pendingEnd = true }
    latest = next
  }

  var needsAlert: Bool { pendingEnd || !pendingRequests.isEmpty }

  func due(at now: Date) -> Bool {
    guard now >= retryAfter, now < latest.expiresAt,
      (-30...15).contains(now.timeIntervalSince(latest.updatedAt))
    else { return false }
    guard let delivered else { return true }
    return needsAlert || latest.runs != delivered.runs || latest.recap != delivered.recap
      || latest.updatedAt.timeIntervalSince(delivered.updatedAt) >= 60
  }

  mutating func sent(_ frame: AwaySnapshot) {
    delivered = frame
    pendingRequests = pendingRequests.filter { $0.value > frame.updatedAt }
    if frame.recap.ended == frame.runs.count { pendingEnd = false }
    retryAfter = .distantPast
    retryDelay = 5
  }

  mutating func failed(at now: Date) {
    retryAfter = now.addingTimeInterval(retryDelay)
    retryDelay = min(retryDelay * 2, 60)
  }
}

protocol AwayPublishing: Actor {
  func publish(_ plaintext: Data, notify: Bool) async throws
  func clear() async throws
}

extension AwayCloud: AwayPublishing {}

@MainActor
final class AwayPublisher: ObservableObject {
  private static let preference = "Swarmbell.Away.enabled"
  private let defaults: UserDefaults
  private let makeCloud: (SwarmbellPairingCredential) -> any AwayPublishing
  let available: Bool
  @Published private(set) var enabled = false
  @Published private(set) var status = ""
  @Published private(set) var cleanupWarning: String?
  private var clearing = Set<UUID>()
  private var cleanupFailures = Set<UUID>()
  private var source: MonitorSnapshot?
  private var phones: [UUID: Phone] = [:]

  @MainActor private final class Phone {
    weak var server: SwarmbellCompanionServer?
    let credential: SwarmbellPairingCredential
    var cloud: (any AwayPublishing)?
    var publication: AwayPublication?
    var write: Task<Void, Never>?
    var handlingRequest = false
    var error: AwayCloudError?

    init(_ server: SwarmbellCompanionServer, _ credential: SwarmbellPairingCredential) {
      self.server = server
      self.credential = credential
    }

    func disconnect() {
      write?.cancel()
      write = nil
      publication = nil
      error = nil
      cloud = nil
    }
  }

  convenience init() {
    self.init(defaults: .standard, available: AwayCloud.isAvailable) {
      AwayCloud(key: $0.secret, channel: $0.serverID)
    }
  }

  init(
    defaults: UserDefaults, available: Bool,
    makeCloud: @escaping (SwarmbellPairingCredential) -> any AwayPublishing
  ) {
    self.defaults = defaults
    self.available = available
    self.makeCloud = makeCloud
    enabled = available && defaults.bool(forKey: Self.preference)
    refreshStatus()
  }

  func setEnabled(_ value: Bool) {
    guard available, enabled != value else { return }
    enabled = value
    defaults.set(value, forKey: Self.preference)
    if !value { source = nil }
    for phone in phones.values {
      if !value { retire(phone) }
      applyAccess(phone)
    }
    refreshStatus()
  }

  func configure(
    server: SwarmbellCompanionServer, credential: SwarmbellPairingCredential, legacy: Bool
  ) {
    guard available, !legacy, phones[credential.serverID] == nil else { return }
    let phone = Phone(server, credential)
    phones[credential.serverID] = phone
    applyAccess(phone)
    refreshStatus()
  }

  private func applyAccess(_ phone: Phone) {
    guard enabled else {
      phone.server?.onAwayRequest = nil
      return
    }
    phone.server?.onAwayRequest = { [weak self, weak phone] request in
      guard let self, let phone, self.enabled, self.phones[phone.credential.serverID] === phone
      else {
        throw AwayCloudError.unavailable
      }
      try await self.receive(request, phone: phone)
    }
  }

  private func receive(_ request: AwayRequest, phone: Phone) async throws {
    try Task.checkCancellation()
    guard !phone.handlingRequest, !clearing.contains(phone.credential.serverID) else {
      throw AwayCloudError.busy
    }
    phone.handlingRequest = true
    defer {
      phone.handlingRequest = false
      refreshStatus()
    }
    let cloud = phone.cloud ?? makeCloud(phone.credential)
    if !request.sendingTest, request.watch == nil {
      try await clear(cloud, for: phone).value
      return
    }
    guard phone.publication == nil else { throw AwayCloudError.busy }

    // Acknowledge a start or test only after the Mac wrote to the iPhone's private zone.
    phone.cloud = cloud
    do {
      let initial: AwayPublication?
      if let watch = request.watch {
        guard let source else { throw AwayCloudError.unavailable }
        initial = try AwayPublication(
          watch: watch, agentIDs: request.agentIDs, source: source, now: Date())
      } else {
        initial = nil
      }
      let payload = try initial.map { try JSONEncoder().encode($0.latest) } ?? Data(request.id.uuidString.utf8)
      // Continue observing while the first write is in flight. A short-lived run may
      // end and disappear from the collector before CloudKit acknowledges the start.
      phone.publication = initial
      try await cloud.publish(payload, notify: initial?.needsAlert ?? true)
      guard phone.cloud === cloud, enabled else { throw AwayCloudError.unavailable }
      try Task.checkCancellation()
      phone.error = nil
      if let initial { phone.publication?.sent(initial.latest) }
    } catch {
      if phone.cloud === cloud {
        // CloudKit may have committed even if the write failed or the peer disconnected.
        let cleanup = clear(cloud, for: phone)
        phone.error = error as? AwayCloudError ?? .service
        _ = await cleanup.result
      }
      throw error
    }
  }

  /// Runs at collector cadence, even after the phone leaves the network. Each device
  /// holds at most one in-flight write and the newest local projection.
  func publish(_ snapshot: MonitorSnapshot) {
    guard enabled else { return }
    source = snapshot
    let now = Date()
    for phone in phones.values {
      guard let cloud = phone.cloud, let expiry = phone.publication?.latest.expiresAt else {
        continue
      }
      guard now < expiry else {
        retire(phone)
        refreshStatus()
        continue
      }
      phone.publication?.update(snapshot, now: now)
      guard !phone.handlingRequest, phone.write == nil, let publication = phone.publication,
        publication.due(at: now)
      else {
        continue
      }
      let frame = publication.latest
      let notify = publication.needsAlert
      phone.write = Task { [weak self, weak phone] in
        guard let phone, phone.cloud === cloud, !Task.isCancelled else { return }
        do {
          try await cloud.publish(JSONEncoder().encode(frame), notify: notify)
          guard phone.cloud === cloud else { return }
          phone.publication?.sent(frame)
          phone.error = nil
        } catch {
          guard phone.cloud === cloud else { return }
          phone.error = error as? AwayCloudError ?? .service
          if phone.error == .missingChannel {
            phone.publication = nil
          } else {
            phone.publication?.failed(at: Date())
          }
        }
        phone.write = nil
        self?.refreshStatus()
      }
    }
  }

  private func retire(_ phone: Phone) {
    if let cloud = phone.cloud {
      _ = clear(cloud, for: phone)
    } else {
      phone.disconnect()
    }
  }

  /// Stop locally before awaiting iCloud. Cleanup survives cancellation of the LAN request,
  /// and a new watch cannot start while its zone is being deleted.
  private func clear(_ cloud: any AwayPublishing, for phone: Phone) -> Task<Void, Error> {
    phone.disconnect()
    let id = phone.credential.serverID
    clearing.insert(id)
    return Task {
      defer {
        clearing.remove(id)
        cleanupWarning =
          cleanupFailures.isEmpty
          ? nil : "Updates stopped. Couldn’t remove the last encrypted copy from iCloud."
      }
      do {
        try await cloud.clear()
        cleanupFailures.remove(id)
      } catch {
        cleanupFailures.insert(id)
        throw error
      }
    }
  }

  func revoke(serverID: UUID) {
    guard let phone = phones.removeValue(forKey: serverID) else { return }
    phone.server?.onAwayRequest = nil
    retire(phone)
    refreshStatus()
  }

  func stop() {
    for id in Array(phones.keys) { revoke(serverID: id) }
    source = nil
  }

  private func refreshStatus() {
    let active = phones.values.filter { $0.publication != nil }.count
    let message: String
    if let error = phones.values.compactMap(\.error).first {
      message = error.localizedDescription
    } else if phones.isEmpty {
      message = "Pair an iPhone with a new code to use Away."
    } else if active == 0 {
      message = "Choose runs in Away on your paired iPhone."
    } else {
      message = active == 1 ? "Watching for one iPhone." : "Watching for \(active) iPhones."
    }
    if status != message { status = message }
  }
}

struct AwaySharingSection: View {
  @ObservedObject var publisher: AwayPublisher

  var body: some View {
    Section("Away") {
      if publisher.available {
        Toggle(
          "Allow Away via iCloud",
          isOn: Binding(
            get: { publisher.enabled }, set: { publisher.setEnabled($0) }))
        Text(
          "Both devices need the same iCloud account. Only encrypted run status and counts are shared. Titles, paths and prompts stay off iCloud."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let warning = publisher.cleanupWarning {
          Label(warning, systemImage: "exclamationmark.triangle").font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
        if publisher.enabled {
          Text(publisher.status)
          Text("Keep this Mac awake. Turning sharing off or quitting Swarmbell ends all watches.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Text("This Mac build supports local sharing only. Use an iCloud-enabled build for Away.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
