import Foundation
import LocalAuthentication
import Security
import SwarmbellCompanion

struct DevicePairing: Sendable, Identifiable {
  let credential: SwarmbellPairingCredential
  let pairedAt: Date
  var id: UUID { credential.serverID }
}

/// A single non-synchronizing login Keychain item, separate from the legacy shared credential.
/// All callers run off the main actor. Keep the lock across Keychain prompts and mutations.
enum DevicePairingStore {
  static let limit = 8
  private static let lock = NSLock()
  private enum Failure: Error { case unavailable, invalidPairings }

  private static var item: [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "local.agentbeacon.mac.companion",
      kSecAttrAccount: "pairing-devices-v1",
      kSecAttrSynchronizable: false,
    ]
  }

  static func load(reset: Bool, allowAuthorization: Bool) throws -> [DevicePairing] {
    try lock.withLock {
      try Task.checkCancellation()
      if reset {
        try delete(allowAuthorization: allowAuthorization)
        return []
      }
      return try read(allowAuthorization: allowAuthorization)
    }
  }

  static func add(_ device: DevicePairing) throws {
    try lock.withLock {
      try Task.checkCancellation()
      let devices = try read(allowAuthorization: true)
      try Task.checkCancellation()
      let data = try encode(devices + [device])
      if devices.isEmpty {
        var fresh = item
        fresh[kSecValueData] = data
        try check(SecItemAdd(fresh as CFDictionary, nil))
      } else {
        try update(data)
      }
    }
  }

  static func remove(id: UUID) throws {
    try lock.withLock {
      try Task.checkCancellation()
      var devices = try read(allowAuthorization: true)
      guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
      devices.remove(at: index)
      try Task.checkCancellation()
      if devices.isEmpty {
        try delete(allowAuthorization: true)
      } else {
        try update(encode(devices))
      }
    }
  }

  private static func query(allowAuthorization: Bool) -> [CFString: Any] {
    var query = item
    if !allowAuthorization {
      let context = LAContext()
      context.interactionNotAllowed = true
      query[kSecUseAuthenticationContext] = context
    }
    return query
  }

  private static func read(allowAuthorization: Bool) throws -> [DevicePairing] {
    var search = query(allowAuthorization: allowAuthorization)
    search[kSecReturnData] = true
    search[kSecMatchLimit] = kSecMatchLimitOne
    var value: CFTypeRef?
    let status = SecItemCopyMatching(search as CFDictionary, &value)
    if status == errSecItemNotFound { return [] }
    try check(status)
    guard let data = value as? Data else { throw Failure.unavailable }
    return try decode(data)
  }

  private static func delete(allowAuthorization: Bool) throws {
    let status = SecItemDelete(query(allowAuthorization: allowAuthorization) as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }

  private static func update(_ data: Data) throws {
    try check(SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary))
  }

  private static func check(_ status: OSStatus) throws {
    switch status {
    case errSecSuccess: return
    case errSecUserCanceled: throw CompanionSharing.CredentialAccessError.authorizationCanceled
    case errSecAuthFailed, errSecInteractionNotAllowed:
      throw CompanionSharing.CredentialAccessError.authorizationRequired
    default: throw Failure.unavailable
    }
  }

  private struct Entry: Codable {
    let link: String
    let pairedAt: Date
  }

  static func encode(_ devices: [DevicePairing]) throws -> Data {
    try validate(devices)
    return try JSONEncoder().encode(
      devices.map { Entry(link: $0.credential.pairingURL, pairedAt: $0.pairedAt) })
  }

  static func decode(_ data: Data) throws -> [DevicePairing] {
    guard data.count <= 4096 else { throw Failure.invalidPairings }
    let devices = try JSONDecoder().decode([Entry].self, from: data).map {
      DevicePairing(
        credential: try SwarmbellPairingCredential(pairingURL: $0.link), pairedAt: $0.pairedAt)
    }
    try validate(devices)
    return devices
  }

  private static func validate(_ devices: [DevicePairing]) throws {
    guard (1...limit).contains(devices.count),
      Set(devices.map(\.id)).count == devices.count,
      Set(devices.map { $0.credential.secret }).count == devices.count
    else { throw Failure.invalidPairings }
  }
}
