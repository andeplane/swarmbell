import CryptoKit
import Foundation

/// The QR's short-lived TLS credential authenticates only the invitation service. The public
/// key pins this Mac's ephemeral exchange. Neither field grants access to the data listener.
struct PairingInvitation {
  let temporary: SwarmbellPairingCredential
  let publicKey: Curve25519.KeyAgreement.PublicKey
  let expiresAt: Date
  static let lifetime: TimeInterval = 120
  static let prefix = "swarmbell://pair?version=2&"

  init(publicKey: Curve25519.KeyAgreement.PublicKey, now: Date = Date()) throws {
    temporary = try .generate()
    self.publicKey = publicKey
    expiresAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 + Self.lifetime))
  }

  var link: String {
    let link = temporary.pairingURL.replacingOccurrences(
      of: "agentbeacon://pair?version=1&", with: Self.prefix)
    let key = publicKey.rawRepresentation.base64EncodedString()
    return "\(link)&expires=\(Int(expiresAt.timeIntervalSince1970))&host=\(key)"
  }

  init(link: String, now: Date = Date()) throws {
    guard link.utf8.count <= 512, link.hasPrefix(Self.prefix),
      let fields = URLComponents(string: link)?.queryItems, fields.count == 5,
      fields[3].name == "expires", let seconds = Int(fields[3].value ?? ""),
      fields[4].name == "host", let key = Data(base64Encoded: fields[4].value ?? ""),
      let boundary = link.range(of: "&expires=")
    else { throw SwarmbellCompanionError.invalidPairingCode }
    temporary = try .init(
      pairingURL: String(link[..<boundary.lowerBound])
        .replacingOccurrences(of: Self.prefix, with: "swarmbell://pair?version=1&"))
    publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
    expiresAt = Date(timeIntervalSince1970: TimeInterval(seconds))
    let remaining = expiresAt.timeIntervalSince(now)
    guard remaining > 0, remaining <= Self.lifetime + 30, self.link == link else {
      throw SwarmbellCompanionError.invalidPairingCode
    }
  }
}

/// Only a device that owns an ephemeral private key can unwrap the approved credential.
/// The comparison code authenticates the specific phone's key to the person at the Mac.
struct PairingExchange {
  let code: String
  private let key: SymmetricKey
  private let context: Data
  private let temporaryID: UUID

  init(
    invitation: PairingInvitation, phoneKey: Curve25519.KeyAgreement.PublicKey,
    agreement: SharedSecret
  ) {
    temporaryID = invitation.temporary.serverID
    var context = Data("Swarmbell pairing v2".utf8)
    context.append(Data(temporaryID.uuidString.utf8))
    context.append(invitation.publicKey.rawRepresentation)
    context.append(phoneKey.rawRepresentation)
    self.context = context
    key = agreement.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: invitation.temporary.secret,
      sharedInfo: context, outputByteCount: 32)
    let comparisonKey = agreement.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: invitation.temporary.secret,
      sharedInfo: context + Data("compare".utf8), outputByteCount: 32)
    let tag = HMAC<SHA256>.authenticationCode(for: context, using: comparisonKey)
    let number = tag.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    code = String(format: "%06u", number % 1_000_000)
  }

  func seal(_ credential: SwarmbellPairingCredential) throws -> Data {
    guard credential.serverID != temporaryID else {
      throw SwarmbellCompanionError.invalidPairingCode
    }
    return try ChaChaPoly.seal(
      Data(credential.pairingURL.utf8), using: key, authenticating: context
    ).combined
  }

  func open(_ data: Data) throws -> SwarmbellPairingCredential {
    let plaintext = try ChaChaPoly.open(.init(combined: data), using: key, authenticating: context)
    guard let link = String(data: plaintext, encoding: .utf8) else {
      throw SwarmbellCompanionError.invalidPairingCode
    }
    let credential = try SwarmbellPairingCredential(pairingURL: link)
    guard credential.serverID != temporaryID else {
      throw SwarmbellCompanionError.invalidPairingCode
    }
    return credential
  }
}
