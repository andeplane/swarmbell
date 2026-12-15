import Foundation
import SwarmbellCompanion
import Testing

@testable import SwarmbellApp

// Only exercise the stored payload. Tests must never read or change a user's pairings.
@Test func devicePairingsRoundTripWithIndependentCredentials() throws {
  let devices = try (0..<DevicePairingStore.limit).map {
    DevicePairing(
      credential: try .generate(), pairedAt: Date(timeIntervalSinceReferenceDate: Double($0)))
  }
  let decoded = try DevicePairingStore.decode(DevicePairingStore.encode(devices))
  #expect(decoded.map(\.id) == devices.map(\.id))
  #expect(decoded.map(\.pairedAt) == devices.map(\.pairedAt))
  #expect(decoded.map { $0.credential.secret } == devices.map { $0.credential.secret })
  let extra = DevicePairing(credential: try .generate(), pairedAt: Date())
  #expect(throws: (any Error).self) { try DevicePairingStore.encode(devices + [extra]) }
}

@Test func invalidDeviceRosterCannotSilentlyReplaceSavedPairings() throws {
  let device = DevicePairing(credential: try .generate(), pairedAt: Date())
  #expect(throws: (any Error).self) { try DevicePairingStore.encode([device, device]) }
  for data in [
    Data("[]".utf8), Data("[{\"link\":\"bad\",\"pairedAt\":0}]".utf8), Data(count: 4097),
  ] {
    #expect(throws: (any Error).self) { try DevicePairingStore.decode(data) }
  }
}
