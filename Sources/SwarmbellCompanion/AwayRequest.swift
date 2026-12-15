import Foundation

/// This pairing-only LAN request selects existing sessions. Raw IDs must never enter CloudKit.
public struct AwayRequest: Codable, Equatable, Sendable {
  public static let capability = "awayV1"
  public let id: UUID
  public let watch: AwayWatch?
  public let agentIDs: [String]
  public let sendingTest: Bool

  public init(watch: AwayWatch? = nil, agentIDs: [String] = [], sendingTest: Bool = false) {
    id = UUID()
    self.watch = watch
    self.agentIDs = agentIDs
    self.sendingTest = sendingTest
  }

  func validate(now: Date) throws {
    if let watch {
      try watch.validate(unlocked: true)
      guard !sendingTest, watch.runs.count == agentIDs.count,
        Set(agentIDs).count == agentIDs.count,
        agentIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }),
        abs(watch.startedAt.timeIntervalSince(now)) <= 30, watch.expiresAt > now
      else { throw SwarmbellCompanionError.invalidFrame }
    } else if !agentIDs.isEmpty {
      throw SwarmbellCompanionError.invalidFrame
    }
  }

  private struct Frame: Codable {
    let kind: String
    let away: AwayRequest
  }

  func frame(now: Date = Date()) throws -> Data {
    try validate(now: now)
    let payload = try JSONEncoder().encode(Frame(kind: Self.capability, away: self))
    guard payload.count <= SwarmbellAnalyticsWire.maximumRequestBytes else {
      throw SwarmbellCompanionError.invalidFrame
    }
    var size = UInt32(payload.count).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) } + payload
  }

  static func decode(_ payload: Data, now: Date = Date()) throws -> Self {
    let request = try decodeForDelivery(payload)
    try request.validate(now: now)
    return request
  }

  /// The Mac checks wall time before starting any watch. Retain the correlation ID
  /// on clock skew so it can respond with a precise error over the paired connection.
  static func decodeForDelivery(_ payload: Data) throws -> Self {
    guard payload.count <= SwarmbellAnalyticsWire.maximumRequestBytes,
      let root = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
      Set(root.keys) == ["kind", "away"],
      let request = root["away"] as? [String: Any],
      Set(request.keys).isSubset(of: ["id", "watch", "agentIDs", "sendingTest"])
    else { throw SwarmbellCompanionError.invalidFrame }
    // Codable would otherwise discard unknown keys and treat an explicit null watch as a stop.
    if let value = request["watch"] {
      guard let watch = value as? [String: Any],
        Set(watch.keys) == ["id", "runs", "startedAt", "expiresAt", "delaySeconds", "notifyOnEnd"],
        let runs = watch["runs"] as? [[String: Any]],
        runs.allSatisfy({ Set($0.keys) == ["token", "provider"] })
      else { throw SwarmbellCompanionError.invalidFrame }
    }
    let frame = try JSONDecoder().decode(Frame.self, from: payload)
    guard frame.kind == capability else { throw SwarmbellCompanionError.unsupportedVersion }
    try frame.away.validate(now: frame.away.watch?.startedAt ?? Date())
    return frame.away
  }
}

public struct AwayResponse: Codable, Sendable {
  public let id: UUID
  public let error: AwayCloudError?
}
