import Foundation
import Testing

@testable import SwarmbellCompanion

private let wireTime = Date(timeIntervalSince1970: 1_800_000_000)
private let wireRuns = [
  AwayRun(token: UUID(), provider: .codex), AwayRun(token: UUID(), provider: .claudeCode),
]
private let wireIDs = ["local:codex:one", "local:claudeCode:two"]

private func selection(
  start: TimeInterval = 0, end: TimeInterval = 600, runs: [AwayRun] = wireRuns
) -> AwayWatch {
  AwayWatch(
    runs: runs, startedAt: wireTime.addingTimeInterval(start),
    expiresAt: wireTime.addingTimeInterval(end), notifyOnEnd: true)
}

/// Deliberately bypass the sender's guards to exercise validation at the Mac boundary.
private struct UncheckedAwayFrame: Encodable {
  var kind = AwayRequest.capability
  let away: AwayRequest
}

@Test func awayWirePreservesRunOrderAndDistinguishesStartTestAndStop() throws {
  let start = AwayRequest(watch: selection(), agentIDs: wireIDs)
  let test = AwayRequest(sendingTest: true)
  let stop = AwayRequest()
  #expect(Set([start.id, test.id, stop.id]).count == 3)
  for request in [start, test, stop] {
    let frame = try request.frame(now: wireTime)
    let payload = Data(frame.dropFirst(4))
    #expect(
      try SwarmbellAnalyticsWire.payloadLength(header: Data(frame.prefix(4))) == payload.count)
    #expect(try AwayRequest.decode(payload, now: wireTime) == request)
    #expect(throws: (any Error).self) {
      _ = try SwarmbellAnalyticsWire.decode(payload, now: wireTime)
    }
  }
}

@Test func awayWireRejectsMixedModesMismatchedSelectionsAndInvalidIDsOnBothSides() throws {
  let invalid = [
    AwayRequest(agentIDs: wireIDs),
    AwayRequest(agentIDs: wireIDs, sendingTest: true),
    AwayRequest(watch: selection(), agentIDs: wireIDs, sendingTest: true),
    AwayRequest(watch: selection(), agentIDs: [wireIDs[0]]),
    AwayRequest(watch: selection(), agentIDs: [wireIDs[0], wireIDs[0]]),
    AwayRequest(watch: selection(), agentIDs: [wireIDs[0], ""]),
    AwayRequest(watch: selection(), agentIDs: [wireIDs[0], String(repeating: "é", count: 257)]),
    AwayRequest(watch: selection(runs: [wireRuns[0], wireRuns[0]]), agentIDs: wireIDs),
    AwayRequest(watch: selection(start: -31), agentIDs: wireIDs),
    AwayRequest(watch: selection(start: 31), agentIDs: wireIDs),
    AwayRequest(watch: selection(start: -10, end: 0), agentIDs: wireIDs),
  ]
  for request in invalid {
    #expect(throws: (any Error).self) { _ = try request.frame(now: wireTime) }
    let payload = try JSONEncoder().encode(UncheckedAwayFrame(away: request))
    #expect(throws: (any Error).self) { _ = try AwayRequest.decode(payload, now: wireTime) }
  }
}

@Test func awayWireAcceptsClockAndUTF8LimitsButBoundsTheCombinedFrame() throws {
  for offset in [-30.0, 30] {
    let request = AwayRequest(
      watch: selection(start: offset), agentIDs: [wireIDs[0], String(repeating: "é", count: 256)])
    let frame = try request.frame(now: wireTime)
    #expect(try AwayRequest.decode(Data(frame.dropFirst(4)), now: wireTime) == request)
  }
  let runs = (0..<AwayWatch.maximumRuns).map { _ in AwayRun(token: UUID(), provider: .pi) }
  let ids = runs.map { $0.token.uuidString + String(repeating: "x", count: 476) }
  let oversized = AwayRequest(watch: selection(runs: runs), agentIDs: ids)
  let payload = try JSONEncoder().encode(UncheckedAwayFrame(away: oversized))
  #expect(payload.count > SwarmbellAnalyticsWire.maximumRequestBytes)
  #expect(throws: SwarmbellCompanionError.invalidFrame) { _ = try oversized.frame(now: wireTime) }
  #expect(throws: SwarmbellCompanionError.invalidFrame) {
    _ = try AwayRequest.decode(payload, now: wireTime)
  }
}

@Test func awayWireRejectsWrongCapabilityUnexpectedFieldsAndInvalidPayloads() throws {
  let frame = try AwayRequest(watch: selection(), agentIDs: wireIDs).frame(now: wireTime)
  let json = try #require(String(data: frame.dropFirst(4), encoding: .utf8))
  for candidate in [
    "", "{", "{}",
    json.replacingOccurrences(of: AwayRequest.capability, with: "awayV2"),
    json.replacingOccurrences(of: #""away":"#, with: #""extra":true,"away":"#),
    json.replacingOccurrences(of: #""agentIDs":"#, with: #""command":"resume","agentIDs":"#),
    json.replacingOccurrences(of: #""provider":"codex""#, with: #""provider":"unknown""#),
  ] {
    #expect(candidate != json)
    #expect(throws: (any Error).self) {
      _ = try AwayRequest.decode(Data(candidate.utf8), now: wireTime)
    }
  }
}

@Test func awayWireRejectsExtraWatchAndRunFieldsAndAmbiguousStopRequests() throws {
  let start = try AwayRequest(watch: selection(), agentIDs: wireIDs).frame(now: wireTime)
  let json = try #require(String(data: start.dropFirst(4), encoding: .utf8))
  let stop = try AwayRequest().frame(now: wireTime)
  let stopJSON = try #require(String(data: stop.dropFirst(4), encoding: .utf8))
  for candidate in [
    json.replacingOccurrences(of: #""runs":"#, with: #""title":"private","runs":"#),
    // Exercise an extra key on the second run only.
    json.replacingOccurrences(
      of: #""provider":"claudeCode""#, with: #""id":"raw","provider":"claudeCode""#),
    stopJSON.replacingOccurrences(of: #""agentIDs":"#, with: #""watch":null,"agentIDs":"#),
  ] {
    #expect(candidate != json && candidate != stopJSON)
    #expect(throws: SwarmbellCompanionError.invalidFrame) {
      _ = try AwayRequest.decode(Data(candidate.utf8), now: wireTime)
    }
  }
}

@Test func awayResponsesCorrelateByRequestIDAndAllowOnlyKnownErrors() throws {
  let request = AwayRequest(sendingTest: true)
  for error: AwayCloudError? in [nil, .missingChannel, .offline] {
    var reply = SwarmbellCompanionEnvelope(generatedAt: wireTime, snapshot: Data())
    reply.awayResponse = AwayResponse(id: request.id, error: error)
    let frame = try SwarmbellCompanionWire.encode(reply)
    let decoded = try SwarmbellCompanionWire.decode(Data(frame.dropFirst(4)))
    #expect(decoded.awayResponse?.id == request.id)
    #expect(decoded.awayResponse?.error == error)
    #expect(decoded.analyticsResponse == nil)
  }
  let invalid = Data(#"{"id":"\#(request.id.uuidString)","error":"private-debug-text"}"#.utf8)
  #expect(throws: DecodingError.self) {
    _ = try JSONDecoder().decode(AwayResponse.self, from: invalid)
  }
}
