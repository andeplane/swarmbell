import CryptoKit
import Foundation
import Testing

@testable import SwarmbellCompanion

@Test func invitationRequiresFreshCanonicalLinkIndependentOfLegacyPairing() throws {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let invitation = try PairingInvitation(
    publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey, now: now)
  let link = invitation.link
  let parsed = try PairingInvitation(link: link, now: now.addingTimeInterval(119))
  #expect(parsed.temporary.serverID == invitation.temporary.serverID)
  #expect(parsed.temporary.secret == invitation.temporary.secret)
  #expect(parsed.expiresAt == now.addingTimeInterval(120))
  #expect(parsed.publicKey.rawRepresentation == invitation.publicKey.rawRepresentation)
  #expect(throws: (any Error).self) { try SwarmbellPairingCredential(pairingURL: link) }
  #expect(throws: (any Error).self) {
    try PairingInvitation(link: link, now: now.addingTimeInterval(120))
  }
  #expect(throws: (any Error).self) {
    try PairingInvitation(link: link, now: now.addingTimeInterval(-60))
  }
  for invalid in [
    invitation.temporary.pairingURL, link + "&host=x", link + "#fragment",
    link.replacingOccurrences(of: "expires=", with: "expires=0"),
    link.replacingOccurrences(of: "expires=1800000120", with: "expires=9223372036854775807"),
    link.replacingOccurrences(of: "version=2", with: "version=1"),
    link.replacingOccurrences(of: "key=", with: "id="),
    link.replacingOccurrences(of: "swarmbell://", with: "https://"),
  ] {
    #expect(throws: (any Error).self) { try PairingInvitation(link: invalid, now: now) }
  }
}

@Test func invitationApprovalBoundToPhoneMacAndInvitation() throws {
  let mac = Curve25519.KeyAgreement.PrivateKey()
  let phone = Curve25519.KeyAgreement.PrivateKey()
  let invitation = try PairingInvitation(publicKey: mac.publicKey)
  let host = PairingExchange(
    invitation: invitation, phoneKey: phone.publicKey,
    agreement: try mac.sharedSecretFromKeyAgreement(with: phone.publicKey))
  let client = PairingExchange(
    invitation: invitation, phoneKey: phone.publicKey,
    agreement: try phone.sharedSecretFromKeyAgreement(with: mac.publicKey))
  #expect(host.code == client.code)
  #expect(host.code.count == 6)
  let numericCode = host.code.allSatisfy(\.isNumber)
  #expect(numericCode)
  #expect(throws: (any Error).self) { try host.seal(invitation.temporary) }
  let credential = try SwarmbellPairingCredential.generate()
  let bytes = try host.seal(credential)
  #expect(bytes.count == invitation.temporary.pairingURL.utf8.count + 28)
  let received = try client.open(bytes)
  #expect(received.pairingURL == credential.pairingURL)
  var corrupt = bytes
  corrupt[corrupt.startIndex] ^= 1
  #expect(throws: (any Error).self) { try client.open(corrupt) }
  let differentPhone = Curve25519.KeyAgreement.PrivateKey()
  let wrongClient = PairingExchange(
    invitation: invitation, phoneKey: differentPhone.publicKey,
    agreement: try differentPhone.sharedSecretFromKeyAgreement(with: mac.publicKey))
  #expect(throws: (any Error).self) { try wrongClient.open(bytes) }
  let differentInvitation = try PairingInvitation(publicKey: mac.publicKey)
  let wrongInvitation = PairingExchange(
    invitation: differentInvitation, phoneKey: phone.publicKey,
    agreement: try phone.sharedSecretFromKeyAgreement(with: mac.publicKey))
  #expect(throws: (any Error).self) { try wrongInvitation.open(bytes) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SWARMBELL_COMPANION_LOOPBACK_TEST"] == "1"))
@MainActor func oneTimePairingWaitsForApprovalAndCannotBeReplayed() async throws {
  let host = try PairingHost()
  let phone = try PairingClient(link: host.link)
  defer {
    phone.stop()
    host.stop()
  }
  var macCode: String?
  var phoneCode: String?
  var credential: SwarmbellPairingCredential?
  var failed = false
  host.onMatch = { macCode = $0 }
  phone.onMatch = { phoneCode = $0 }
  phone.onApproved = { credential = $0 }
  host.onFailure = { failed = true }
  phone.onFailure = { failed = true }
  let fresh = try SwarmbellPairingCredential.generate()
  try host.start()
  #expect(throws: (any Error).self) { try host.approve(fresh) }
  phone.start()
  for _ in 0..<200 {
    if failed || (macCode != nil && phoneCode != nil) { break }
    try await Task.sleep(for: .milliseconds(50))
  }
  try #require(!failed && macCode != nil && macCode == phoneCode)
  #expect(credential == nil)
  try host.approve(fresh)
  #expect(throws: (any Error).self) { try host.approve(fresh) }
  for _ in 0..<100 {
    if failed || credential != nil { break }
    try await Task.sleep(for: .milliseconds(50))
  }
  #expect(!failed)
  #expect(credential?.serverID == fresh.serverID)
  #expect(credential?.secret == fresh.secret)
  #expect(throws: (any Error).self) { try host.start() }
}
