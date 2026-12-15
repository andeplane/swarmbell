import SwarmbellCompanion
import SwiftUI
import UserNotifications

struct AwayView: View {
  @ObservedObject var model: SwarmbellPhoneModel
  @ObservedObject var away: PhoneAway
  @ObservedObject var purchase: AwayPurchase
  @Environment(\.scenePhase) private var phase
  @State private var selection: Set<String> = []
  @State private var hours = 2
  @State private var delay = 120
  @State private var onEnd = false
  @State private var remote = false
  @State private var upgrade = false
  @State private var stopping = false
  @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
  @AppStorage("away.delay") private var savedDelay = 120
  @AppStorage("away.hours") private var savedHours = 2
  @AppStorage("away.end") private var savedEnd = false

  private var canDeliver: Bool {
    AwayCloud.isAvailable && model.client?.supportsAway == true && model.isConnected
  }

  private var pollingWatch: UUID? {
    guard phase == .active, !away.busy, !away.needsCleanup, let session = away.session,
      session.remote
    else { return nil }
    return session.watch.id
  }

  var body: some View {
    NavigationStack {
      TimelineView(.periodic(from: .now, by: 5)) { context in
        List {
          if let session = away.session {
            monitor(session, now: context.date)
          } else if let snapshot = model.snapshot, model.isCurrent(at: context.date) {
            choose(snapshot)
          } else {
            Section {
              ContentUnavailableView {
                Label(
                  model.isPaired ? "Start near your Mac" : "Watch a run", systemImage: "bell.badge")
              } description: {
                Text(
                  "Choose a running agent on your network. Swarmbell waits before alerting so short requests stay quiet."
                )
              } actions: {
                NavigationLink(model.isPaired ? "Check connection" : "Pair your Mac") {
                  PairingView(model: model)
                }.buttonStyle(.borderedProminent)
              }
            }
          }
          if away.busy {
            ProgressView("Updating monitoring…")
          }
          if let message = away.message {
            Text(message).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently)
          }
          if away.hasMailbox && away.session == nil {
            Section {
              Button("Remove iCloud delivery data", role: .destructive) { stopping = true }
                .disabled(away.busy)
            } footer: {
              Text(
                "Remove the private mailbox and its alert subscription. Your Mac will stay paired.")
            }
          }
          Section {
            Button {
              upgrade = true
            } label: {
              HStack {
                Label("Swarmbell Away", systemImage: "rectangle.stack")
                Spacer()
                if purchase.unlocked {
                  Image(systemName: "checkmark.circle").accessibilityLabel("Unlocked")
                } else {
                  Text("One-time upgrade").font(.subheadline).foregroundStyle(.secondary)
                }
              }.frame(minHeight: 44)
            }
          } footer: {
            Text("Watch one run free. Unlock groups, saved settings and a recap of what changed.")
          }
        }
      }
      .navigationTitle("Away")
      .refreshable { await away.refresh() }
      .sheet(isPresented: $upgrade) { NavigationStack { AwayPurchaseView(purchase: purchase) } }
      .confirmationDialog(
        away.session == nil ? "Remove iCloud delivery data?" : "Stop monitoring these runs?",
        isPresented: $stopping
      ) {
        Button(
          away.session == nil ? "Remove iCloud delivery data" : "Stop monitoring",
          role: .destructive
        ) {
          Task {
            await away.stop(client: model.client)
            selection.removeAll()
          }
        }
      } message: {
        Text(
          away.session == nil
            ? "You can set up delivery again from your Mac’s network."
            : "Your agents will keep running. The recap will be cleared.")
      }
      .task(id: phase) {
        guard phase == .active else { return }
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings()
          .authorizationStatus
      }
      .task(id: pollingWatch) {
        guard let id = pollingWatch else { return }
        // The Mac sends a quiet heartbeat every minute. APNs is reserved for alerts.
        while !Task.isCancelled, let session = away.session, session.watch.id == id,
          session.watch.expiresAt > Date()
        {
          await away.refresh()
          do { try await Task.sleep(for: .seconds(20)) } catch { return }
        }
      }
      .onChange(of: purchase.unlocked, initial: true) { _, owned in
        if owned {
          hours = savedHours
          delay = savedDelay
          onEnd = savedEnd
        } else {
          selection.removeAll()
          hours = 2
          delay = 120
          onEnd = false
        }
      }
      .onChange(of: model.credential?.serverID) { _, _ in
        selection.removeAll()
        remote = false
      }
    }
  }

  @ViewBuilder private func choose(_ snapshot: MonitorSnapshot) -> some View {
    let candidates = snapshot.agents.filter { $0.freshness == .current && $0.state.isActive }
    let selected = candidates.filter { selection.contains($0.id) }
    if selected.count != selection.count {
      Section {
        Text("A selected run is no longer available. Review the remaining runs before starting.")
        Button("Clear unavailable selections") { selection.formIntersection(candidates.map(\.id)) }
          .disabled(away.busy)
      }
    }
    if candidates.isEmpty {
      ContentUnavailableView(
        "No active runs", systemImage: "bell",
        description: Text("Start work in a supported tool on your Mac."))
    } else {
      Section {
        ForEach(candidates) { agent in
          Button {
            if selection.contains(agent.id) {
              selection.remove(agent.id)
            } else if !purchase.unlocked && !selected.isEmpty {
              upgrade = true
            } else if selected.count < AwayWatch.maximumRuns {
              selection.insert(agent.id)
            }
          } label: {
            HStack(alignment: .center, spacing: 12) {
              Image(systemName: selection.contains(agent.id) ? "checkmark.circle.fill" : "circle")
                .font(.title3).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(agent.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                let attention =
                  snapshot.providers.first(where: { $0.harness == agent.harness })?
                  .observesAttention == true
                Text(
                  agent.harness.displayName
                    + (attention ? " · Requests and activity" : " · Activity only")
                )
                .font(.subheadline).foregroundStyle(.secondary)
              }.tint(Color.primary)
            }.frame(minHeight: 44)
          }.accessibilityAddTraits(selection.contains(agent.id) ? .isSelected : [])
            .disabled(away.busy)
        }
      } header: {
        Text(selected.isEmpty ? "Choose runs" : "\(selected.count) selected")
      } footer: {
        Text("Activity-only sources can’t alert you to questions or approvals.")
      }
      Section {
        Picker("Watch for", selection: $hours) {
          ForEach([1, 2, 4, 8, 12, 24], id: \.self) {
            Text($0 == 1 ? "1 hour" : "\($0) hours").tag($0)
          }
        }
        Picker("Alert after", selection: $delay) {
          Text("Immediately").tag(0)
          Text("30 seconds").tag(30)
          Text("1 minute").tag(60)
          Text("2 minutes").tag(120)
          Text("5 minutes").tag(300)
        }
        Toggle("Alert when all turns end", isOn: $onEnd)
        if canDeliver || remote {
          Toggle("Deliver using iCloud", isOn: $remote)
          if remote && canDeliver {
            Button("Send test alert") {
              Task {
                await away.test(client: model.client)
                notificationStatus = await UNUserNotificationCenter.current().notificationSettings()
                  .authorizationStatus
              }
            }.disabled(away.needsCleanup)
            if notificationStatus == .denied {
              Link(
                "Allow alerts in Settings",
                destination: URL(string: UIApplication.openSettingsURLString)!)
            }
          }
        }
      } footer: {
        if remote && away.needsCleanup {
          Text("Remove the previous iCloud delivery data before setting up a new watch.")
        } else if remote && !canDeliver {
          Text(
            "iCloud delivery is unavailable. Reconnect to your Mac or turn off this option to watch locally."
          )
        } else if remote {
          Text(
            "Both devices need the same iCloud account. Your Mac encrypts status before upload. Apple can see timing and routing. Notifications contain no session details. Keep your Mac awake with Swarmbell open."
          )
        } else {
          Text(
            "Local monitoring works while this app is open on your Mac’s network."
              + (canDeliver
                ? ""
                : " For iCloud delivery, pair again with an updated Mac and enable Allow Away via iCloud in Mac Settings.")
          )
        }
      }.disabled(away.busy)
      Section {
        Button("Start monitoring") {
          guard selected.count == selection.count else { return }
          if selected.count > 1 && !purchase.unlocked {
            upgrade = true
            return
          }
          Task { [remote, hours, delay, onEnd] in
            await away.start(
              agents: selected, hours: hours, delay: delay, onEnd: onEnd, remote: remote,
              model: model, purchase: purchase)
            guard away.session != nil else { return }
            if purchase.unlocked {
              savedHours = hours
              savedDelay = delay
              savedEnd = onEnd
            }
            if remote {
              notificationStatus = await UNUserNotificationCenter.current().notificationSettings()
                .authorizationStatus
            }
          }
        }.frame(minHeight: 44).disabled(
          selected.isEmpty || selected.count != selection.count
            || away.busy || (remote && (!canDeliver || away.needsCleanup)))
      }
    }
  }

  @ViewBuilder private func monitor(_ session: PhoneAway.Session, now: Date) -> some View {
    let expired = now >= session.watch.expiresAt
    let stale =
      expired || away.needsCleanup
      || (session.remote
        ? now.timeIntervalSince(away.latest?.updatedAt ?? .distantPast) > 90
        : !model.isCurrent(at: now))
    Section {
      Label(
        expired
          ? "Monitoring ended"
          : stale
            ? "Waiting for an update"
            : session.remote ? "Following via iCloud" : "Following locally",
        systemImage: expired ? "clock" : stale ? "exclamationmark.triangle" : "bell.badge"
      )
      .font(.headline)
      if let frame = away.latest {
        LabeledContent("Last update") { Text(frame.updatedAt, style: .relative) }
      }
      if !expired { LabeledContent("Until") { Text(session.watch.expiresAt, style: .time) } }
    } footer: {
      if stale {
        Text("These are last-known states. A lost connection doesn’t mean work finished.")
      } else if !session.remote {
        Text("Keep this app open and connected to your Mac to monitor locally.")
      }
    }
    if let frame = away.latest {
      Section(stale ? "Last known" : "Watched runs") {
        ForEach(Array(frame.runs.enumerated()), id: \.element.run.token) { index, row in
          VStack(alignment: .leading, spacing: 5) {
            Text(session.labels[index]).font(.headline).lineLimit(3)
            let provider = Harness(rawValue: row.run.provider.rawValue)?.displayName ?? "Agent"
            Text(provider + " · " + label(row.state))
              .foregroundStyle(row.state == .needsYou && !stale ? Color.orange : Color.secondary)
            if row.coverage != .attention {
              Text(row.coverage == .unavailable ? "Status unavailable" : "Activity only").font(
                .caption)
            }
          }
        }
      }
      if purchase.unlocked {
        Section("Since you started") {
          LabeledContent("Input requests", value: String(frame.recap.requests))
          LabeledContent("Runs resumed", value: String(frame.recap.resumed))
          LabeledContent("Turns ended", value: String(frame.recap.ended))
        }
      }
    }
    Section {
      if session.remote && !expired && !away.needsCleanup {
        if notificationStatus == .denied {
          Link(
            "Notifications are off. Open Settings",
            destination: URL(string: UIApplication.openSettingsURLString)!)
        }
        Button("Refresh") { Task { await away.refresh() } }.disabled(away.busy)
      }
      Button("Stop monitoring", role: .destructive) { stopping = true }.disabled(away.busy)
    }
  }

  private func label(_ state: AwayState) -> String {
    switch state {
    case .needsYou: "Needs you"
    case .finished: "Turn finished"
    case .unknown: "Unknown"
    default: state.rawValue.capitalized
    }
  }
}
