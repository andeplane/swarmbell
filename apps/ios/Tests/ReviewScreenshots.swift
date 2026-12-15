import StoreKit
import StoreKitTest
import SwiftUI
import UIKit
import XCTest

@testable import Swarmbell

/// Run via scripts/review-iphone.sh on a clean simulator. The external simctl
/// process, rather than the unit-test host, can capture the whole phone.
final class ReviewScreenshots: XCTestCase {
  @MainActor
  func testReviewScreens() async throws {
    #if targetEnvironment(simulator)
      try XCTSkipUnless(
        ProcessInfo.processInfo.environment["SWARMBELL_REVIEW_SCREENSHOTS"] == "1",
        "Opt in on a dedicated iPhone simulator to capture the App Store screens.")

      let model = SwarmbellPhoneModel()
      guard !model.isPaired, model.pairingError == nil, model.snapshot == nil,
        model.away.session == nil
      else {
        XCTFail("Use a clean, unpaired simulator for screenshots.")
        return
      }

      let catalog = try XCTUnwrap(
        Bundle(for: ReviewScreenshots.self).url(forResource: "Swarmbell", withExtension: "storekit")
      )
      let store = try SKTestSession(contentsOf: catalog)
      store.resetToDefaultState()
      defer { store.resetToDefaultState() }
      store.disableDialogs = true
      guard store.disableDialogs else {
        XCTFail("The simulator must support local StoreKit testing.")
        return
      }
      store.clearTransactions()
      let purchase = AwayPurchase()
      await purchase.start()
      await purchase.loadOffer()
      let offer = try XCTUnwrap(purchase.product, purchase.offerError ?? "Missing local offer")
      XCTAssertEqual(offer.type, .nonConsumable)
      XCTAssertEqual(offer.price, Decimal(199) / 100)

      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      let previous = scene.keyWindow
      let window = UIWindow(windowScene: scene)
      window.overrideUserInterfaceStyle = .light
      defer {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }

      @MainActor func showTab(_ tab: Int) {
        window.rootViewController = UIHostingController(
          rootView: PhoneTabs(
            model: model, away: model.away, purchase: purchase,
            notifications: PhoneNotifications(), selectedTab: .constant(tab)))
        window.makeKeyAndVisible()
      }

      showTab(0)
      try await capture("01-Agents", in: window)
      showTab(2)
      try await capture("02-Connection", in: window)
      showTab(1)
      try await capture("03-Statistics", in: window)

      let report = UIHostingController(
        rootView: NavigationStack {
          OfflineReportInspector(data: .example(), example: true)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { window.rootViewController?.dismiss(animated: false) }
              }
            }
        })
      window.rootViewController?.present(report, animated: false)
      try await capture("04-Fictional-week", in: window)
      report.dismiss(animated: false)

      showTab(3)
      try await capture("05-Away", in: window)
      let sheet = UIHostingController(
        rootView: NavigationStack { AwayPurchaseView(purchase: purchase) })
      window.rootViewController?.present(sheet, animated: false)
      // The actual purchase sheet checks the catalog again when it appears.
      try await Task.sleep(for: .milliseconds(400))
      let deadline = ContinuousClock.now + .seconds(10)
      while purchase.operation != nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard purchase.operation == nil, !purchase.unlocked, !purchase.pending,
        purchase.product?.displayPrice == offer.displayPrice, !offer.displayPrice.isEmpty,
        purchase.offerError == nil, AppStore.canMakePayments
      else {
        XCTFail("The one-time purchase is unavailable. Refusing to capture the review image.")
        return
      }
      try await capture("06-Swarmbell-Away-IAP", in: window)
      sheet.dismiss(animated: false)
    #else
      throw XCTSkip("Review screenshots run on a dedicated simulator.")
    #endif
  }

  @MainActor
  private func capture(_ name: String, in window: UIWindow) async throws {
    // Allow the SwiftUI navigation bar, tab bar and chart to finish rendering.
    try await Task.sleep(for: .milliseconds(750))
    guard window.isKeyWindow, window.windowScene?.activationState == .foregroundActive else {
      XCTFail("The Swarmbell window must be visible to capture \(name).")
      return
    }
    window.layoutIfNeeded()
    let marker = URL.documentsDirectory.appending(path: "swarmbell-capture")
    try name.write(to: marker, atomically: true, encoding: .utf8)
    let deadline = ContinuousClock.now + .seconds(90)
    while FileManager.default.fileExists(atPath: marker.path) {
      guard ContinuousClock.now < deadline else {
        XCTFail("No simulator capture for \(name). Run scripts/review-iphone.sh.")
        return
      }
      try await Task.sleep(for: .milliseconds(150))
    }
  }
}
