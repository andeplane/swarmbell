import Foundation
import Testing

@testable import SwarmbellCompanion

private let awayKey = Data(repeating: 0x38, count: 32)
private let awayNow = Date(timeIntervalSince1970: 1_800_000_000)
private let awayBody = Data("Private status for the selected runs".utf8)

@Test func awayEnvelopeIsRandomAndBoundToDeviceKeyAndChannel() throws {
  let channel = UUID()
  let cipher = try AwayCrypto(key: awayKey, channel: channel)
  let wire = try cipher.seal(awayBody, now: awayNow)
  let fresh = try cipher.seal(awayBody, now: awayNow)
  #expect(wire != fresh)
  #expect(wire.range(of: awayBody) == nil)
  let phone = try AwayCrypto(key: awayKey, channel: channel)
  let frame = try #require(try phone.open(wire, after: nil, now: awayNow))
  #expect(frame.body == awayBody)

  for wrong in [
    try AwayCrypto(key: Data(repeating: 0x75, count: 32), channel: channel),
    try AwayCrypto(key: awayKey, channel: UUID()),
  ] {
    #expect(throws: AwayCloudError.invalidFrame) {
      try wrong.open(wire, after: nil, now: awayNow)
    }
  }
  for offset in [0, 12, wire.count - 1] {
    var corrupt = wire
    corrupt[offset] ^= 1
    #expect(throws: AwayCloudError.invalidFrame) {
      try phone.open(corrupt, after: nil, now: awayNow)
    }
  }
}

@Test func awayReloadIsIdempotentButRejectsRollbackAndEquivocation() throws {
  let cipher = try AwayCrypto(key: awayKey, channel: UUID())
  let current = try cipher.seal(awayBody, now: awayNow)
  let frame = try #require(try cipher.open(current, after: nil, now: awayNow))
  let saved = try JSONEncoder().encode(frame.cursor)
  let restored = try JSONDecoder().decode(AwayCrypto.Cursor.self, from: saved)
  let repeated = try cipher.open(current, after: restored, now: awayNow.addingTimeInterval(60))
  #expect(repeated?.body == awayBody)
  for issuedAt in [awayNow.addingTimeInterval(-1), awayNow] {
    let rollback = try cipher.seal(Data([1]), now: issuedAt)
    #expect(throws: AwayCloudError.replayed) {
      try cipher.open(rollback, after: restored, now: awayNow)
    }
  }
  let next = try cipher.seal(Data([2]), now: awayNow.addingTimeInterval(1))
  #expect(try cipher.open(next, after: restored, now: awayNow)?.body == Data([2]))
}

@Test func awayExpiryAndSkewAreCheckedOnEveryRead() throws {
  let cipher = try AwayCrypto(key: awayKey, channel: UUID())
  let wire = try cipher.seal(awayBody, now: awayNow)
  let expiry = awayNow.addingTimeInterval(AwayCrypto.lifetime)
  let current = try #require(try cipher.open(wire, after: nil, now: expiry.addingTimeInterval(-1)))
  #expect(try cipher.open(wire, after: current.cursor, now: expiry) == nil)
  #expect(throws: AwayCloudError.clockSkew) {
    try cipher.open(wire, after: nil, now: awayNow.addingTimeInterval(-31))
  }
}

@Test func awayEnvelopeBoundsBothPlaintextAndCiphertext() throws {
  #expect(throws: AwayCloudError.invalidKey) {
    try AwayCrypto(key: Data(repeating: 0, count: 31), channel: UUID())
  }
  let cipher = try AwayCrypto(key: awayKey, channel: UUID())
  let maximum = Data(repeating: 0xff, count: AwayCrypto.maximumBytes)
  let wire = try cipher.seal(maximum, now: awayNow)
  #expect(try cipher.open(wire, after: nil, now: awayNow)?.body == maximum)
  #expect(throws: AwayCloudError.invalidFrame) { try cipher.seal(Data()) }
  #expect(throws: AwayCloudError.invalidFrame) { try cipher.seal(maximum + Data([1])) }
  for invalid in [Data(), Data(wire.dropLast()), maximum + maximum + Data([0])] {
    #expect(throws: AwayCloudError.invalidFrame) {
      try cipher.open(invalid, after: nil, now: awayNow)
    }
  }
}

@Test func awayCloudFailsClosedWithoutProvisioning() async throws {
  guard !AwayCloud.isAvailable else { return }
  let mailbox = AwayCloud(key: awayKey, channel: UUID())
  await #expect(throws: AwayCloudError.unavailable) { try await mailbox.prepareReceiver() }
  await #expect(throws: AwayCloudError.unavailable) {
    try await mailbox.publish(awayBody, notify: true)
  }
  await #expect(throws: AwayCloudError.unavailable) { try await mailbox.fetch() }
  await #expect(throws: AwayCloudError.unavailable) { try await mailbox.clear() }
  await #expect(throws: AwayCloudError.missingChannel) { try await mailbox.fetch() }
}
