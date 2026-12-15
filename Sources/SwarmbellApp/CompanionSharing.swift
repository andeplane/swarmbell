import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import Security
import SwarmbellCompanion
import SwarmbellCore
import SwiftUI

@MainActor
final class CompanionSharing: ObservableObject {
  @Published private(set) var enabled = false
  @Published private(set) var status = "Sharing is off"
  @Published private(set) var peerCount = 0
  @Published private(set) var pairingImage: NSImage?
  @Published private(set) var authorizationRequired = false
  @Published private(set) var devices: [DevicePairing] = []
  @Published private(set) var hasLegacyPairing = false
  @Published private(set) var ready = false
  @Published private(set) var comparisonCode: String?
  @Published private(set) var invitationMessage: String?
  @Published private(set) var savingDevice = false
  @Published private(set) var removingDevice = false
  @Published private(set) var expiresAt: Date?
  let away = AwayPublisher()
  private var servers: [UUID: SwarmbellCompanionServer] = [:]
  private var counts: [UUID: Int] = [:]
  private var invitation: PairingHost?
  private var approval: Task<Void, Never>?
  private var generation = UUID()
  private let resetPendingKey = "companionPairingResetPending"
  private var reports: [String: Data] = [:]
  private var lastReports = Date.distantPast
  private var history: HistoryStore?
  private var startupTask: Task<Void, Never>?
  private var startupIntent: UUID?
  enum CredentialAccessError: Error {
    case authorizationRequired, authorizationCanceled
  }
  private let credentialOperation: @Sendable (Bool, Bool) throws -> SwarmbellPairingCredential?
  // Existing pairings stay in their original Keychain service after the rebrand.
  private nonisolated static let service = "local.agentbeacon.mac.companion"
  // Canceling a Task cannot interrupt an OS Keychain dialog. Serialize even canceled workers
  // so a second enable/reset cannot race the first worker's credential read or creation.
  private nonisolated static let credentialLock = NSLock()

  init(
    credentialOperation: @escaping @Sendable (Bool, Bool) throws -> SwarmbellPairingCredential? = {
      try CompanionSharing.loadCredential(reset: $0, allowAuthorization: $1)
    }
  ) {
    self.credentialOperation = credentialOperation
    if UserDefaults.standard.bool(forKey: resetPendingKey) {
      authorizationRequired = true
      status = "Authorize sharing to finish resetting the previous pairing."
    } else if UserDefaults.standard.bool(forKey: "companionSharingEnabled") {
      // Launch never summons an authorization dialog. Only a deliberate enable/retry may.
      beginStartup(reset: false, allowAuthorization: false)
    }
  }

  func enable() {
    guard !enabled, startupTask == nil else { return }
    beginStartup(
      reset: UserDefaults.standard.bool(forKey: resetPendingKey), allowAuthorization: true)
  }

  private func beginStartup(reset: Bool, allowAuthorization: Bool) {
    let intent = UUID()
    startupIntent = intent
    enabled = true
    authorizationRequired = false
    status =
      reset
      ? "Resetting companion pairing…"
      : (allowAuthorization
        ? "Authorizing sharing. Respond to macOS Keychain if prompted."
        : "Starting companion sharing…")
    UserDefaults.standard.set(true, forKey: "companionSharingEnabled")
    let operation = credentialOperation
    startupTask = Task { [weak self] in
      do {
        // Security.framework may wait for macOS authorization. Never block app startup or
        // the main actor while that dialog is pending; authentication itself is unchanged.
        let worker = Task.detached(priority: .utility) {
          let legacy = try operation(reset, allowAuthorization)
          let devices = try DevicePairingStore.load(
            reset: reset, allowAuthorization: allowAuthorization)
          return (legacy, devices)
        }
        let (legacy, devices) = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard let self, self.startupIntent == intent, !Task.isCancelled else { return }
        self.startupTask = nil
        self.devices = devices
        self.hasLegacyPairing = legacy != nil
        if let legacy { try self.startServer(credential: legacy, legacy: true) }
        for device in devices { try self.startServer(credential: device.credential, legacy: false) }
        self.ready = true
        self.status = self.servers.isEmpty ? "Ready to pair an iPhone" : "Starting sharing…"
        if reset { UserDefaults.standard.removeObject(forKey: self.resetPendingKey) }
        self.startupIntent = nil
      } catch {
        guard let self, self.startupIntent == intent, !Task.isCancelled else { return }
        self.stop()
        if let accessError = error as? CredentialAccessError {
          self.authorizationRequired = true
          switch accessError {
          case .authorizationRequired:
            self.status =
              reset
              ? "Pairing reset needs Keychain permission. Choose Authorize sharing to finish the reset."
              : "Sharing needs permission to read your saved pairing. Choose Authorize sharing to let macOS ask."
          case .authorizationCanceled:
            self.status =
              reset
              ? "Pairing reset authorization was canceled. Choose Authorize sharing to finish the reset."
              : "Keychain authorization was canceled. Your saved pairing is unchanged. Choose Authorize sharing to retry."
          }
        } else {
          self.status =
            reset
            ? "Pairing could not be reset. Unlock your login Keychain and try again."
            : "Pairing could not start. Check that your login Keychain is unlocked and try again."
        }
        self.enabled = false
      }
    }
  }

  private func startServer(credential: SwarmbellPairingCredential, legacy: Bool) throws {
    let id = credential.serverID
    guard servers[id] == nil else { throw SwarmbellCompanionError.invalidPairingCode }
    let server = SwarmbellCompanionServer(credential: credential)
    server.onAnalyticsQuery = { [weak self, weak server] query in
      guard let self, let server, self.enabled, self.servers[id] === server,
        let history = self.history,
        let timeZone = TimeZone(identifier: query.timeZoneID)
      else { throw SwarmbellCompanionError.analyticsUnavailable }
      try query.validate()
      // Query existing persisted aggregates only. This never collects or changes agent state.
      let report = try await history.report(
        from: query.from, to: query.to, timeZone: timeZone,
        harness: query.harness.flatMap(Harness.init(rawValue:)))
      guard self.enabled, self.servers[id] === server, !Task.isCancelled else {
        throw SwarmbellCompanionError.analyticsUnavailable
      }
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      return try encoder.encode(report)
    }
    server.onStatus = { [weak self, weak server] message in
      Task { @MainActor in
        guard let self, let server, self.servers[id] === server else { return }
        self.status = message
      }
    }
    server.onPeerCount = { [weak self, weak server] count in
      Task { @MainActor in
        guard let self, let server, self.servers[id] === server else { return }
        self.counts[id] = count
        self.peerCount = self.counts.values.reduce(0, +)
        self.lastReports = .distantPast
      }
    }
    try server.start()
    servers[id] = server
    away.configure(server: server, credential: credential, legacy: legacy)
  }

  func beginInvitation() {
    cancelInvitation()
    guard enabled, ready, devices.count < DevicePairingStore.limit else { return }
    do {
      let host = try PairingHost()
      invitation = host
      expiresAt = host.expiresAt
      host.onFailure = { [weak self, weak host] in
        guard let self, let host, self.invitation === host else { return }
        self.cancelInvitation()
        self.invitationMessage =
          "Invitation expired or disconnected. Create a new code to try again."
      }
      host.onMatch = { [weak self, weak host] code in
        guard let self, let host, self.invitation === host else { return }
        self.pairingImage = nil
        self.comparisonCode = code
      }
      host.onSent = { [weak self, weak host] in
        guard let self, let host, self.invitation === host else { return }
        self.cancelInvitation()
        self.invitationMessage = "Pairing approved. Check your iPhone for the first update."
      }
      try host.start()
      let filter = CIFilter.qrCodeGenerator()
      filter.message = Data(host.link.utf8)
      guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
        let image = CIContext().createCGImage(output, from: output.extent)
      else { throw SwarmbellCompanionError.invalidPairingCode }
      pairingImage = NSImage(cgImage: image, size: .init(width: 260, height: 260))
    } catch {
      cancelInvitation()
      invitationMessage =
        "Could not create an invitation. Check local network access and try again."
    }
  }

  func cancelInvitation() {
    approval?.cancel()
    approval = nil
    savingDevice = false
    invitation?.stop()
    invitation = nil
    pairingImage = nil
    expiresAt = nil
    invitationMessage = nil
    comparisonCode = nil
  }

  func approveInvitation() {
    guard let host = invitation, let comparisonCode, !comparisonCode.isEmpty,
      !savingDevice, enabled, ready, host.expiresAt > Date()
    else { return }
    savingDevice = true
    approval = Task { [weak self, weak host] in
      guard let self, let host, self.invitation === host, !Task.isCancelled else { return }
      do {
        let device = try DevicePairing(credential: .generate(), pairedAt: Date())
        let worker = Task.detached(priority: .userInitiated) { try DevicePairingStore.add(device) }
        try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        do {
          guard !Task.isCancelled, self.enabled, self.invitation === host, host.expiresAt > Date()
          else { throw CancellationError() }
          try self.startServer(credential: device.credential, legacy: false)
          try host.approve(device.credential)
          self.devices.append(device)
        } catch {
          self.disconnectDevice(device.id)
          // The phone never received this credential. Discard any unfinished insertion.
          Task.detached(priority: .utility) { try DevicePairingStore.remove(id: device.id) }
          throw error
        }
      } catch {
        guard self.invitation === host else { return }
        self.cancelInvitation()
        self.invitationMessage =
          "Could not finish pairing. Check your login Keychain and try again."
      }
    }
  }

  private func disconnectDevice(_ id: UUID) {
    away.revoke(serverID: id)
    servers.removeValue(forKey: id)?.stop()
    devices.removeAll { $0.id == id }
    counts.removeValue(forKey: id)
    peerCount = counts.values.reduce(0, +)
  }

  func removeDevice(_ device: DevicePairing) {
    guard !removingDevice, ready, devices.contains(where: { $0.id == device.id }) else { return }
    removingDevice = true
    let current = generation
    Task {
      defer { removingDevice = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try DevicePairingStore.remove(id: device.id)
        }.value
        self.disconnectDevice(device.id)
        if self.enabled && self.servers.isEmpty { self.status = "Ready to pair an iPhone" }
      } catch {
        if self.generation == current {
          self.status = "Could not remove this iPhone. Check Keychain access and try again."
        }
      }
    }
  }

  func stop() {
    startupIntent = nil
    startupTask?.cancel()
    startupTask = nil
    generation = UUID()
    cancelInvitation()
    away.stop()
    for server in servers.values { server.stop() }
    servers.removeAll()
    devices.removeAll()
    hasLegacyPairing = false
    ready = false
    counts.removeAll()
    enabled = false
    authorizationRequired = false
    peerCount = 0
    reports = [:]
    lastReports = .distantPast
    history = nil
    status = "Sharing is off"
  }

  func disable() {
    UserDefaults.standard.set(false, forKey: "companionSharingEnabled")
    stop()
  }

  func copyPairingLink() {
    guard enabled, let invitation, pairingImage != nil, invitation.expiresAt > Date() else {
      return
    }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    pasteboard.setString(invitation.link, forType: .string)
  }

  func resetPairing() {
    UserDefaults.standard.set(true, forKey: resetPendingKey)
    disable()
    beginStartup(reset: true, allowAuthorization: true)
  }

  func publish(_ snapshot: MonitorSnapshot, history: HistoryStore?) async {
    guard enabled, ready else { return }
    self.history = history
    away.publish(snapshot)
    guard peerCount > 0 else { return }
    let current = generation
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    if peerCount > 0, Date().timeIntervalSince(lastReports) >= 30, let history {
      lastReports = Date()
      let to = Date()
      for (name, days) in [("week", 7), ("month", 30)] {
        if let report = try? await history.report(
          from: to.addingTimeInterval(-Double(days) * 86_400), to: to,
          timeZone: TimeZone(identifier: "Europe/Oslo") ?? .current, harness: nil),
          let data = try? encoder.encode(report)
        {
          reports[name] = data
        }
      }
    }
    guard enabled, generation == current,
      let data = try? encoder.encode(snapshot)
    else { return }
    do {
      let envelope = SwarmbellCompanionEnvelope(
        generatedAt: Date(), snapshot: data, reports: reports)
      for (id, server) in servers where counts[id, default: 0] > 0 {
        try server.publish(envelope: envelope)
      }
    } catch {
      status = "The latest update could not be shared. Waiting for the next refresh."
    }
  }

  private nonisolated static func loadCredential(
    reset: Bool, allowAuthorization: Bool
  ) throws -> SwarmbellPairingCredential? {
    credentialLock.lock()
    defer { credentialLock.unlock() }
    try Task.checkCancellation()
    let authenticationUI =
      allowAuthorization ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
    if reset {
      let result = SecItemDelete(
        [
          kSecClass: kSecClassGenericPassword, kSecAttrService: service,
          kSecAttrAccount: "pairing-v1", kSecUseAuthenticationUI: authenticationUI,
        ] as CFDictionary)
      try checkAuthorizationResult(result)
      guard result == errSecSuccess || result == errSecItemNotFound else {
        throw SwarmbellError("Pairing key could not be reset")
      }
      return nil
    }
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service,
      kSecAttrAccount: "pairing-v1", kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne, kSecUseAuthenticationUI: authenticationUI,
    ]
    var item: CFTypeRef?
    let result = SecItemCopyMatching(query as CFDictionary, &item)
    try checkAuthorizationResult(result)
    if result == errSecSuccess, let data = item as? Data,
      let url = String(data: data, encoding: .utf8)
    {
      return try .init(pairingURL: url)
    }
    guard result == errSecItemNotFound else { throw SwarmbellError("Pairing key unavailable") }
    // Fresh installations use individual keys only. Never re-create a shared legacy key.
    return nil
  }

  private nonisolated static func checkAuthorizationResult(_ result: OSStatus) throws {
    if result == errSecUserCanceled { throw CredentialAccessError.authorizationCanceled }
    if result == errSecInteractionNotAllowed || result == errSecAuthFailed {
      throw CredentialAccessError.authorizationRequired
    }
  }
}

struct CompanionSettingsSection: View {
  @ObservedObject var sharing: CompanionSharing
  @State private var showPairing = false
  @State private var confirmReset = false
  @State private var removing: DevicePairing?

  var body: some View {
    Section("iPhone companion") {
      Toggle(
        "Share with paired iPhone",
        isOn: Binding(
          get: { sharing.enabled },
          set: { $0 ? sharing.enable() : sharing.disable() }))
      Text(sharing.status).font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if sharing.authorizationRequired && !sharing.enabled {
        Button("Authorize sharing…") { sharing.enable() }
      }
      if sharing.ready {
        HStack {
          Button("Pair iPhone…") { showPairing = true }
            .disabled(sharing.devices.count >= DevicePairingStore.limit || sharing.removingDevice)
          Text("\(sharing.peerCount) connected").font(.caption).foregroundStyle(.secondary)
        }
        if sharing.devices.count >= DevicePairingStore.limit {
          Text("Remove an iPhone to pair another.").font(.caption)
        }
        ForEach(sharing.devices) { device in
          LabeledContent {
            Button("Remove…") { removing = device }.disabled(sharing.removingDevice)
          } label: {
            Text("iPhone · \(device.id.uuidString.prefix(6))")
            Text("Paired \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        if sharing.hasLegacyPairing {
          Text("Earlier phones share a local key. Reset all pairings to revoke that key.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if sharing.hasLegacyPairing || !sharing.devices.isEmpty {
          Button("Reset all pairings…") { confirmReset = true }.disabled(sharing.removingDevice)
        }
      }
    }
    .sheet(isPresented: $showPairing, onDismiss: { sharing.cancelInvitation() }) {
      PairingSheet(sharing: sharing)
    }
    .alert("Reset all iPhone pairings?", isPresented: $confirmReset) {
      Button("Reset pairings", role: .destructive) { sharing.resetPairing() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("All phones will need to scan a new code.")
    }
    .alert(item: $removing) { phone in
      Alert(
        title: Text("Remove iPhone · \(phone.id.uuidString.prefix(6))?"),
        message: Text("This iPhone will lose access to updates until paired again."),
        primaryButton: .destructive(Text("Remove")) { sharing.removeDevice(phone) },
        secondaryButton: .cancel())
    }
    if sharing.ready { AwaySharingSection(publisher: sharing.away) }
  }
}

private struct PairingSheet: View {
  @ObservedObject var sharing: CompanionSharing
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Pair iPhone").font(.title2.bold())
      if let code = sharing.comparisonCode {
        Text("Does this code match the one on your iPhone?")
        Text(code).font(.system(size: 36, weight: .medium, design: .monospaced))
          .frame(maxWidth: .infinity).accessibilityLabel(
            code.map(String.init).joined(separator: " "))
        Text(
          "Only approve a match. This phone will be able to see agent titles, projects, status and statistics."
        )
        .fixedSize(horizontal: false, vertical: true)
      } else if let image = sharing.pairingImage {
        Text(
          "Open Connection → Scan pairing code in Swarmbell on your iPhone. Keep both devices on the same Wi-Fi network."
        )
        .fixedSize(horizontal: false, vertical: true)
        Image(nsImage: image).interpolation(.none).resizable()
          .frame(width: 260, height: 260).padding(16).background(.white)
          .frame(maxWidth: .infinity)
          .accessibilityLabel("Private Swarmbell invitation QR code")
      } else if let message = sharing.invitationMessage {
        Text(message).fixedSize(horizontal: false, vertical: true)
      }
      if let expiry = sharing.expiresAt {
        HStack {
          Text("Invitation expires in")
          Text(expiry, style: .timer).monospacedDigit()
        }.font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        if sharing.pairingImage != nil {
          Button("Copy pairing link") { sharing.copyPairingLink() }
        } else if sharing.invitationMessage != nil {
          Button("New code") { sharing.beginInvitation() }
        }
        Spacer()
        Button(sharing.invitationMessage == nil ? "Cancel" : "Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
        if sharing.comparisonCode != nil {
          Button(sharing.savingDevice ? "Pairing…" : "Pair this iPhone") {
            sharing.approveInvitation()
          }
          .buttonStyle(.borderedProminent).disabled(sharing.savingDevice)
        }
      }
    }
    .padding(24).frame(width: 420)
    .onAppear { sharing.beginInvitation() }
  }
}
