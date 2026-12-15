import SwiftUI
import UIKit

struct PairingView: View {
  @ObservedObject var model: SwarmbellPhoneModel
  @State private var pairingText = ""
  @State private var scannerPresented = false
  @State private var forgetPresented = false
  @Environment(\.openURL) private var openURL

  var body: some View {
    Form {
      if let progress = model.pairingProgress {
        Section("Pairing") {
          if let code = model.comparisonCode {
            Text(code).font(.largeTitle.monospacedDigit().weight(.semibold))
              .frame(maxWidth: .infinity)
              .accessibilityLabel(code.map(String.init).joined(separator: " "))
          } else {
            ProgressView().frame(maxWidth: .infinity)
          }
          Text(progress)
          Button("Cancel pairing") { model.cancelPairing() }
        }
      } else {
        Section {
          Label(
            model.isConnected
              ? "Connected to your Mac" : model.isPaired ? "Mac paired" : "Pair your Mac",
            systemImage: model.isConnected ? "checkmark.circle.fill" : "desktopcomputer"
          )
          .font(.headline)
          if model.isPaired {
            Text(model.connectionStatus).foregroundStyle(.secondary)
              .accessibilityAddTraits(.updatesFrequently)
            if let credential = model.credential {
              LabeledContent("Pairing ID", value: String(credential.serverID.uuidString.prefix(6)))
            }
          }
          if model.isConnected && model.snapshot != nil {
            NavigationLink("View agents") { AgentsView(model: model) }
          }
          Text(
            "Your Mac collects agent status. Keep both devices on the same Wi-Fi network for live details and statistics."
          )
          .font(.subheadline).foregroundStyle(.secondary)
        }
        Section(model.isPaired ? "Pair another Mac" : "Connect") {
          Text(
            "On your Mac, open Swarmbell → Settings → iPhone companion. Enable sharing and choose Pair iPhone. Scan the code, then confirm the match on your Mac."
          )
          .font(.subheadline)
          Button {
            scannerPresented = true
          } label: {
            Label("Scan pairing code", systemImage: "qrcode.viewfinder")
          }
          DisclosureGroup("Use a pairing link") {
            SecureField("Paste the complete link", text: $pairingText)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Pair with this Mac") {
              model.pair(pairingText)
              pairingText = ""
            }.disabled(pairingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
          if model.isPaired {
            Text("The current pairing stays active until another Mac sends a verified update.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if let error = model.pairingError {
          Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        if model.isPaired {
          Section {
            Button("Reconnect") {
              model.stop()
              model.start()
            }
            Button("Forget this Mac", role: .destructive) { forgetPresented = true }
          }
        }
        if !model.isConnected && (model.isPaired || model.pairingError != nil) {
          Section("Mac not appearing?") {
            Text(
              "Keep sharing enabled on the Mac and allow Local Network access on this iPhone. If an invitation expired, choose New code on the Mac."
            )
            .font(.subheadline)
            Button("Open iPhone Settings") {
              if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
          }
        }
      }
      Section("Privacy") {
        Text(
          "Session titles, project paths and statistics travel over your encrypted local connection. Optional Away delivery uses encrypted status updates in iCloud. Keep pairing links private."
        )
        .font(.footnote).foregroundStyle(.secondary)
        Link("Privacy Policy", destination: URL(string: "https://swarmbell.ai/privacy.html")!)
        Link("Support", destination: URL(string: "https://swarmbell.ai/support.html")!)
      }
    }
    .navigationTitle("Connection")
    .sheet(isPresented: $scannerPresented) {
      NavigationStack {
        PairingScanner { code in
          scannerPresented = false
          model.pair(code)
        }
        .navigationTitle("Scan pairing code").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { scannerPresented = false }
          }
        }
      }
    }
    .confirmationDialog(
      "Forget your paired Mac?", isPresented: $forgetPresented, titleVisibility: .visible
    ) {
      Button("Forget Mac", role: .destructive) { model.forget() }
    } message: {
      Text(
        "You can pair again using the code in Swarmbell on your Mac. Remove this phone in Mac Settings to revoke its access there too."
      )
    }
  }
}
