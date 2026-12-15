import CloudKit
import Foundation
import Security

public enum AwayCloudError: String, Codable, LocalizedError, Sendable, Equatable {
  case unavailable, noAccount, missingChannel, offline, quota, busy, service
  case invalidKey, invalidFrame, replayed, clockSkew

  public var errorDescription: String? {
    switch self {
    case .unavailable: "This build does not support iCloud delivery. Local pairing still works."
    case .noAccount: "Sign in to the same iCloud account on both devices to use Away."
    case .missingChannel:
      "Check that both devices use the same iCloud account and set up Away again."
    case .offline: "Couldn’t reach iCloud. Check your internet connection and try again."
    case .quota: "Your iCloud storage is full. Free some space and try again."
    case .busy: "An Away update is in progress. Try again shortly."
    case .service: "iCloud could not complete the Away update. Try again later."
    case .invalidKey: "The Away key is invalid. Set up Away again."
    case .invalidFrame: "Couldn’t authenticate the Away update. Check the pairing on your Mac."
    case .replayed: "This Away update is older than the one already received."
    case .clockSkew: "Check that both devices have the correct date and time."
    }
  }

  fileprivate static func sanitized(_ error: any Error) -> AwayCloudError {
    if let error = error as? AwayCloudError { return error }
    guard let error = error as? CKError else { return .service }
    switch error.code {
    case .notAuthenticated, .accountTemporarilyUnavailable: return .noAccount
    case .networkUnavailable, .networkFailure: return .offline
    case .zoneNotFound, .userDeletedZone: return .missingChannel
    case .quotaExceeded: return .quota
    case .badContainer, .missingEntitlement: return .unavailable
    default: return .service
    }
  }
}

/// Keep one instance for the life of a pairing. Only the receiver creates the private zone,
/// so a Mac on another account cannot silently write to its own unrelated copy.
public actor AwayCloud {
  public static let containerIdentifier = "iCloud.dev.andeplane.Swarmbell"

  /// CKContainer can raise an exception if used in an unprovisioned app.
  public static var isAvailable: Bool {
    #if os(macOS)
      guard let task = SecTaskCreateFromSelf(nil) else { return false }
      func contains(_ entitlement: String, _ value: String) -> Bool {
        let values = SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? [String]
        return values?.contains(value) == true
      }
      return contains("com.apple.developer.icloud-container-identifiers", containerIdentifier)
        && contains("com.apple.developer.icloud-services", "CloudKit")
    #else
      // iOS has no public SecTask API. Opt in only in the CloudKit-provisioned app target.
      return Bundle.main.object(forInfoDictionaryKey: "SwarmbellAwayContainer") as? String
        == containerIdentifier
    #endif
  }

  private let mailbox: AwayMailbox
  private let key: Data
  private var writing: Task<Void, Error>?
  private var revoked = false
  private var cursorKey: String { "Swarmbell.Away.cursor." + mailbox.name }

  public init(key: Data, channel: UUID) {
    self.key = key
    mailbox = AwayMailbox(channel: channel)
  }

  /// Call on the phone before passing the channel and its secret to the Mac.
  public func prepareReceiver() async throws {
    guard key.count == 32 else { throw AwayCloudError.invalidKey }
    try await write { try await $0.prepare() }
  }

  /// Only the minimal, sanitized Away projection belongs here, never the LAN envelope.
  public func publish(_ plaintext: Data, notify: Bool) async throws {
    let cipher = try AwayCrypto(key: key, channel: mailbox.channel)
    let wire = try cipher.seal(plaintext)
    try await write { try await $0.replace(wire, notify: notify) }
  }

  /// A generic push is just a hint to fetch. An empty or expired mailbox has no current state.
  public func fetch() async throws -> Data? {
    guard !revoked else { throw AwayCloudError.missingChannel }
    let cipher = try AwayCrypto(key: key, channel: mailbox.channel)
    do {
      guard let wire = try await mailbox.read() else { return nil }
      guard !revoked else { throw AwayCloudError.missingChannel }
      let defaults = UserDefaults.standard
      let cursor = try defaults.data(forKey: cursorKey).map {
        try JSONDecoder().decode(AwayCrypto.Cursor.self, from: $0)
      }
      guard let verified = try cipher.open(wire, after: cursor) else { return nil }
      if cursor != verified.cursor {
        defaults.set(try JSONEncoder().encode(verified.cursor), forKey: cursorKey)
      }
      return verified.body
    } catch {
      throw AwayCloudError.sanitized(error)
    }
  }

  /// Retire the actor immediately and drain the previous write before deleting the zone.
  /// A failed cleanup can be retried. The caller also discards its local pairing key.
  public func clear() async throws {
    revoked = true
    _ = await writing?.result
    do {
      try await mailbox.remove()
      UserDefaults.standard.removeObject(forKey: cursorKey)
    } catch {
      throw AwayCloudError.sanitized(error)
    }
  }

  private func write(_ body: @escaping @Sendable (AwayMailbox) async throws -> Void) async throws {
    guard !revoked else { throw AwayCloudError.missingChannel }
    guard writing == nil else { throw AwayCloudError.busy }
    try Task.checkCancellation()
    let operation = Task { [mailbox] in try await body(mailbox) }
    writing = operation
    defer { writing = nil }
    do {
      try await operation.value
      guard !revoked else { throw AwayCloudError.missingChannel }
    } catch {
      throw AwayCloudError.sanitized(error)
    }
  }
}

/// Keep all CloudKit objects within nonisolated operations, including on macOS 13.
private struct AwayMailbox: Sendable {
  let channel: UUID
  var name: String { "Away-" + channel.uuidString }
  private var zone: CKRecordZone.ID { CKRecordZone.ID(zoneName: name) }
  private var statusID: CKRecord.ID { CKRecord.ID(recordName: "latest", zoneID: zone) }
  private var subscriptionID: String { "Bell-" + channel.uuidString }

  private func database() async throws -> CKDatabase {
    guard AwayCloud.isAvailable else { throw AwayCloudError.unavailable }
    let container = CKContainer(identifier: AwayCloud.containerIdentifier)
    guard try await container.accountStatus() == .available else { throw AwayCloudError.noAccount }
    return container.privateCloudDatabase
  }

  func prepare() async throws {
    let database = try await database()
    do {
      _ = try await database.recordZone(for: zone)
    } catch {
      guard Self.alreadyRemoved(error) else { throw error }
      _ = try await database.save(CKRecordZone(zoneID: zone))
    }
    do {
      _ = try await database.subscription(for: subscriptionID)
      return
    } catch let error as CKError where error.code == .unknownItem {
      // A new mailbox needs exactly one subscription, scoped to its alert record type.
    }
    let subscription = CKQuerySubscription(
      recordType: "AwayAlert", predicate: NSPredicate(value: true), subscriptionID: subscriptionID,
      options: [.firesOnRecordCreation, .firesOnRecordUpdate])
    subscription.zoneID = zone
    let notification = CKSubscription.NotificationInfo()
    notification.alertBody = "Swarmbell has an update."
    notification.soundName = "default"
    subscription.notificationInfo = notification
    _ = try await database.save(subscription)
  }

  func replace(_ wire: Data, notify: Bool) async throws {
    let database = try await database()
    let status = CKRecord(recordType: "AwayStatus", recordID: statusID)
    status["sealed"] = wire
    var records = [status]
    if notify {
      // Alert only on deliberate pulses, never on status refreshes. Both records have
      // stable names to bound storage and commit together in the same custom zone.
      let alertID = CKRecord.ID(recordName: "bell", zoneID: zone)
      let alert = CKRecord(recordType: "AwayAlert", recordID: alertID)
      alert["pulse"] = Data(UUID().uuidString.utf8)
      records.append(alert)
    }
    let results = try await database.modifyRecords(
      saving: records, deleting: [], savePolicy: .allKeys, atomically: true)
    for record in records {
      guard let result = results.saveResults[record.recordID] else { throw AwayCloudError.service }
      _ = try result.get()
    }
  }

  func read() async throws -> Data? {
    let database = try await database()
    do {
      let record = try await database.record(for: statusID)
      guard record.recordType == "AwayStatus", let wire = record["sealed"] as? Data else {
        throw AwayCloudError.invalidFrame
      }
      return wire
    } catch let error as CKError where error.code == .unknownItem {
      return nil
    }
  }

  func remove() async throws {
    let database = try await database()
    // Remove the channel even when subscription deletion fails. A missing channel
    // prevents further publishing from any Mac that still has the old key.
    var failure: AwayCloudError?
    do {
      try await database.deleteSubscription(withID: subscriptionID)
    } catch {
      if !Self.alreadyRemoved(error) { failure = .sanitized(error) }
    }
    do {
      try await database.deleteRecordZone(withID: zone)
    } catch {
      if !Self.alreadyRemoved(error) { throw error }
    }
    if let failure { throw failure }
  }

  private static func alreadyRemoved(_ error: any Error) -> Bool {
    guard let error = error as? CKError else { return false }
    return [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code)
  }
}
