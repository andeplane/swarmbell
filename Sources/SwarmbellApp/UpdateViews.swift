import SwiftUI

struct UpdatePrompt: View {
  let version: MacVersion
  let skip: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 10) {
        Label("Swarmbell \(version.string) available", systemImage: "arrow.down.circle")
          .font(.subheadline.weight(.medium))
        Spacer(minLength: 0)
        Link("Download", destination: version.download)
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .accessibilityLabel("Download Swarmbell \(version.string) for Mac")
        Button("Skip Version", action: skip)
          .buttonStyle(.borderless)
          .help("Hide this version in the menu. You can still download it in Settings.")
      }
      Text("Quit Swarmbell, unzip the download and replace the app in Applications.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .font(.caption)
  }
}

struct UpdateSettings: View {
  @ObservedObject var updates: SoftwareUpdates

  var body: some View {
    Section("Software updates") {
      if let installed = updates.installed {
        HStack {
          Text("Swarmbell \(installed.string)")
          Spacer()
          if updates.checking {
            ProgressView().controlSize(.small).accessibilityLabel("Checking for updates")
          }
          Button("Check Now") { Task { await updates.check() } }
            .disabled(updates.checking)
        }
        if let version = updates.available {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Link("Download \(version.string)", destination: version.download)
              Spacer()
              Link("Release notes", destination: version.notes)
            }
            Text("Quit Swarmbell, unzip the download and replace the app in Applications.")
              .font(.caption).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
          }
        }
        if updates.failed {
          Label(
            "Couldn’t check GitHub for updates. Try again later.",
            systemImage: "wifi.exclamationmark"
          )
          .font(.caption).foregroundStyle(.secondary)
        } else if !updates.checking, let date = updates.lastCheck {
          HStack {
            Text(updates.available == nil ? "Up to date" : "Last checked")
            Spacer()
            Text(date, format: .dateTime.month().day().hour().minute())
          }
          .font(.caption).foregroundStyle(.secondary)
        }
        Toggle(isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) })) {
          Text("Check for updates daily")
          Text(
            "Checks GitHub and shows new releases in the menu bar. Downloads only start when you choose."
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Link(
          "View Swarmbell releases",
          destination: URL(string: "https://github.com/andeplane/swarmbell/releases")!)
      }
    }
  }
}
