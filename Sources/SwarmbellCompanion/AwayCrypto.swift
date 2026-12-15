import CryptoKit
import Foundation

/// One direction only. The Mac is the single writer for a randomly named phone mailbox.
/// Neither the channel name nor the local network pairing link is a decryption key.
struct AwayCrypto: Sendable {
  static let maximumBytes = 64 * 1024
  static let lifetime: TimeInterval = 24 * 60 * 60

  /// Persist only the authenticated high-water mark. Reading the very same latest snapshot
  /// again is allowed, but an older snapshot or different ciphertext at that time is not.
  struct Cursor: Codable, Equatable, Sendable {
    let issuedAt: Date
    let digest: Data
  }

  private struct Message: Codable {
    let issuedAt: Date
    let body: Data
  }

  private let secret: SymmetricKey
  private let context: Data

  init(key: Data, channel: UUID) throws {
    guard key.count == 32 else { throw AwayCloudError.invalidKey }
    let purpose = Data("Swarmbell/Away/mac-to-phone/status/v1".utf8)
    let channelID = Data(channel.uuidString.utf8)
    context = purpose + channelID
    secret = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: key), salt: channelID, info: purpose, outputByteCount: 32
    )
  }

  func seal(_ body: Data, now: Date = Date()) throws -> Data {
    guard !body.isEmpty, body.count <= Self.maximumBytes,
      now.timeIntervalSince1970.isFinite
    else { throw AwayCloudError.invalidFrame }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let message = try encoder.encode(Message(issuedAt: now, body: body))
    // CryptoKit generates a fresh random nonce for every seal, independent of the clock.
    let box = try AES.GCM.seal(message, using: secret, authenticating: context)
    guard let wire = box.combined else { throw AwayCloudError.invalidFrame }
    return wire
  }

  func open(_ wire: Data, after previous: Cursor?, now: Date = Date()) throws
    -> (body: Data, cursor: Cursor)?
  {
    // Include headroom for JSON base64 encoding, nonce and tag. Check before allocating.
    guard wire.count <= 2 * Self.maximumBytes,
      let box = try? AES.GCM.SealedBox(combined: wire),
      let plaintext = try? AES.GCM.open(box, using: secret, authenticating: context),
      let message = try? JSONDecoder().decode(Message.self, from: plaintext),
      !message.body.isEmpty, message.body.count <= Self.maximumBytes
    else { throw AwayCloudError.invalidFrame }

    let age = now.timeIntervalSince(message.issuedAt)
    guard age.isFinite, age >= -30 else { throw AwayCloudError.clockSkew }
    guard age < Self.lifetime else { return nil }
    let cursor = Cursor(issuedAt: message.issuedAt, digest: Data(SHA256.hash(data: wire)))
    if let previous, cursor != previous, cursor.issuedAt <= previous.issuedAt {
      throw AwayCloudError.replayed
    }
    return (message.body, cursor)
  }
}
