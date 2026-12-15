import StoreKit
import SwiftUI

@MainActor
final class AwayPurchase: ObservableObject {
  static let productID = "dev.andeplane.AgentBeacon.away"

  enum Operation {
    case loading, buying, restoring
  }

  @Published private(set) var unlocked = false
  @Published private(set) var hasCheckedEntitlement = false
  @Published private(set) var product: Product?
  @Published private(set) var operation: Operation?
  @Published private(set) var offerError: String?
  @Published private(set) var message: String?
  @Published private(set) var pending = false

  private var updates: Task<Void, Never>?
  private var revision = 0

  deinit { updates?.cancel() }

  /// Call on launch and on foregrounding. Ownership comes from StoreKit, even
  /// when the App Store can't return the product catalog.
  func start() async {
    if updates == nil {
      updates = Task { [weak self] in
        for await result in StoreKit.Transaction.updates {
          guard let self, !Task.isCancelled else { return }
          await self.handle(result)
        }
      }
    }
    await refreshEntitlement()
  }

  private func refreshEntitlement() async {
    // A purchase or a refund may arrive while this sequence is suspended.
    revision += 1
    let requested = revision
    var owned = false
    var unverified = false
    for await result in StoreKit.Transaction.currentEntitlements {
      switch result {
      case .verified(let transaction):
        if transaction.productID == Self.productID, transaction.productType == .nonConsumable,
          transaction.revocationDate == nil
        {
          owned = true
        }
      case .unverified(let transaction, _):
        if transaction.productID == Self.productID { unverified = true }
      }
    }
    guard requested == revision, !Task.isCancelled else { return }
    unlocked = owned
    hasCheckedEntitlement = true
    if owned {
      pending = false
      message = nil
    } else if unverified {
      message = Self.verificationError
    }
  }

  private static let verificationError =
    "The App Store couldn’t verify this purchase. Try Restore Purchases before buying again."

  private func handle(_ result: VerificationResult<StoreKit.Transaction>) async {
    switch result {
    case .verified(let transaction):
      guard transaction.productID == Self.productID, transaction.productType == .nonConsumable
      else { return }
      revision += 1
      unlocked = transaction.revocationDate == nil
      hasCheckedEntitlement = true
      pending = false
      message = unlocked ? nil : "The App Store revoked this purchase. One run is still free."
      await transaction.finish()
    case .unverified(let transaction, _):
      guard transaction.productID == Self.productID else { return }
      pending = false
      message = Self.verificationError
      await refreshEntitlement()
    }
  }

  func loadOffer() async {
    guard !unlocked, operation == nil, !pending, AppStore.canMakePayments else { return }
    operation = .loading
    offerError = nil
    defer { operation = nil }
    do {
      let products = try await Product.products(for: [Self.productID])
      product = products.first { $0.id == Self.productID && $0.type == .nonConsumable }
      if product == nil {
        offerError = "Swarmbell Away isn’t available in the App Store right now."
      }
    } catch {
      product = nil
      offerError = "Couldn’t load the price. Check your connection and try again."
    }
  }

  func buy(using purchase: PurchaseAction) async {
    guard hasCheckedEntitlement, !unlocked, operation == nil, !pending, let product,
      AppStore.canMakePayments
    else { return }
    operation = .buying
    message = nil
    defer { operation = nil }
    do {
      switch try await purchase(product) {
      case .success(let result):
        await handle(result)
      case .pending:
        pending = !unlocked
      case .userCancelled:
        break
      @unknown default:
        message = "Couldn’t confirm the purchase. Try Restore Purchases."
      }
    } catch StoreKitError.userCancelled {
      return
    } catch {
      message = "Couldn’t confirm the purchase. Check your connection and try Restore Purchases."
    }
  }

  func restore() async {
    guard operation == nil else { return }
    operation = .restoring
    message = nil
    defer { operation = nil }
    do {
      // Only explicit user action may trigger the App Store sign-in prompt.
      try await AppStore.sync()
      await refreshEntitlement()
      if pending, !unlocked {
        // StoreKit doesn't deliver a transaction when an Ask to Buy request is
        // declined. Allow a deliberate retry after a manual App Store sync.
        pending = false
        message = "No completed purchase yet. If your request is still pending, wait for approval."
      } else if !unlocked, message == nil {
        message = "No Swarmbell Away purchase was found for this Apple Account."
      }
    } catch StoreKitError.userCancelled {
      return
    } catch {
      message = "Couldn’t restore purchases. Check your connection and Apple Account."
    }
  }
}
