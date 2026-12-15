import StoreKit
import SwiftUI

struct AwayPurchaseView: View {
  @ObservedObject var purchase: AwayPurchase
  @Environment(\.purchase) private var purchaseAction
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      Section {
        Label("Follow several runs together", systemImage: "bell.badge")
          .font(.headline)
        Text("Choose the runs that matter and get one recap when you check back.")
        Label("Group related alerts", systemImage: "rectangle.stack")
        Label("Save your monitoring settings", systemImage: "slider.horizontal.3")
      } footer: {
        Text("Keep Swarmbell running on your paired Mac. Available alerts vary by coding tool.")
      }

      if purchase.unlocked {
        Section {
          Label("Swarmbell Away is unlocked", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
          Button("Done") { dismiss() }
        }
      } else {
        Section {
          offer
          Button(purchase.operation == .restoring ? "Restoring…" : "Restore Purchases") {
            Task { await purchase.restore() }
          }
          .disabled(purchase.operation != nil)
        } footer: {
          if let message = purchase.message ?? purchase.offerError {
            Text(message).accessibilityAddTraits(.updatesFrequently)
          }
        }
        Section {
          Button("Keep watching one run for free") { dismiss() }
        }
      }
    }
    .navigationTitle("Swarmbell Away")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      await purchase.start()
      await purchase.loadOffer()
    }
  }

  @ViewBuilder private var offer: some View {
    if purchase.pending {
      Label(
        "Purchase pending. Swarmbell Away will unlock automatically after approval.",
        systemImage: "clock")
    } else if !AppStore.canMakePayments {
      Text("In-app purchases are disabled on this device.")
    } else if !purchase.hasCheckedEntitlement || purchase.operation == .loading {
      ProgressView("Checking the App Store…")
    } else if let product = purchase.product {
      Button {
        Task { await purchase.buy(using: purchaseAction) }
      } label: {
        Text(purchase.operation == .buying ? "Confirming…" : "Unlock for \(product.displayPrice)")
          .font(.headline)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .disabled(purchase.operation != nil)
      Text("One-time purchase. No subscription.").font(.footnote).foregroundStyle(.secondary)
    } else {
      Button("Retry loading price") { Task { await purchase.loadOffer() } }
        .disabled(purchase.operation != nil)
    }
  }
}
