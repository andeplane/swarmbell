import StoreKit
import StoreKitTest
import XCTest

@testable import Swarmbell

final class AwayStoreKitTests: XCTestCase {
  // SKTestSession controls one shared local store. Run these tests serially.
  private func makeSession() throws -> SKTestSession {
    let file = try XCTUnwrap(
      Bundle(for: AwayStoreKitTests.self).url(forResource: "Swarmbell", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: file)
    session.resetToDefaultState()
    session.clearTransactions()
    session.disableDialogs = true
    // A simulator without StoreKitTest services can fall back to a real
    // Apple Account sign-in prompt. Never attempt a restore in that case.
    _ = try XCTUnwrap(
      session.disableDialogs ? session : nil, "Local StoreKit testing is unavailable")
    return session
  }

  @MainActor
  func testFreeOfferAndRestoreWithoutPurchaseStayLocked() async throws {
    let session = try makeSession()
    defer { session.resetToDefaultState() }
    let purchase = AwayPurchase()
    await purchase.start()
    XCTAssertTrue(purchase.hasCheckedEntitlement)
    XCTAssertFalse(purchase.unlocked)
    await purchase.loadOffer()
    let offer = try XCTUnwrap(purchase.product)
    XCTAssertEqual(offer.id, "dev.andeplane.AgentBeacon.away")
    XCTAssertEqual(offer.type, .nonConsumable)
    XCTAssertEqual(offer.price, Decimal(199) / 100)

    await purchase.restore()
    XCTAssertFalse(purchase.unlocked)
    XCTAssertTrue(session.allTransactions().isEmpty)
  }

  @MainActor
  func testOnePurchasePersistsAcrossModelsAndRefundRemovesAccess() async throws {
    let session = try makeSession()
    defer {
      session.clearTransactions()
      session.resetToDefaultState()
    }

    // The app owns one transaction listener. Simulate a relaunch by letting
    // the previous listener finish its purchase and exit before starting another.
    weak var previous: AwayPurchase?
    do {
      let first = AwayPurchase()
      previous = first
      await first.start()
      XCTAssertFalse(first.unlocked)
      try await session.buyProduct(identifier: AwayPurchase.productID)
      try await waitForUpdate(first, unlocked: true)
    }
    let deadline = ContinuousClock.now + .seconds(30)
    while previous != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertNil(previous, "The previous launch is still consuming StoreKit updates")
    let original = try XCTUnwrap(session.allTransactions().first)
    XCTAssertEqual(original.productIdentifier, AwayPurchase.productID)

    // The next launch must recover from StoreKit without loading the price,
    // initiating another purchase or requiring an explicit restore.
    let next = AwayPurchase()
    await next.start()
    XCTAssertTrue(next.unlocked)
    XCTAssertNil(next.product)
    await next.restore()
    XCTAssertTrue(next.unlocked)
    XCTAssertNil(next.message)
    XCTAssertEqual(
      Set(session.allTransactions().map(\.originalTransactionIdentifier)),
      [original.originalTransactionIdentifier])

    try session.refundTransaction(identifier: original.identifier)
    try await waitForUpdate(next, unlocked: false)
    let afterRefund = AwayPurchase()
    await afterRefund.start()
    XCTAssertFalse(afterRefund.unlocked)
  }

  /// Wait for the real updates listener, without masking a missed event by refreshing.
  @MainActor
  private func waitForUpdate(
    _ purchase: AwayPurchase, unlocked: Bool, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while purchase.unlocked != unlocked, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(purchase.unlocked, unlocked, file: file, line: line)
  }
}
