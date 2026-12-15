import CryptoKit
import Foundation
@preconcurrency import Network

/// A temporary listener, entirely separate from the data servers. It accepts one phone
/// and closes discovery when that phone proves possession of the invitation secret.
@MainActor
public final class PairingHost {
  public var onMatch: ((String) -> Void)?
  public var onFailure: (() -> Void)?
  public var onSent: (() -> Void)?
  public var link: String { invitation.link }
  public var expiresAt: Date { invitation.expiresAt }
  private let privateKey = Curve25519.KeyAgreement.PrivateKey()
  private let invitation: PairingInvitation
  private var listener: NWListener?
  private var peer: NWConnection?
  private var exchange: PairingExchange?
  private var expiry: Task<Void, Never>?
  private var started = false

  public init() throws {
    invitation = try PairingInvitation(publicKey: privateKey.publicKey)
  }

  public func start() throws {
    guard !started, expiresAt > Date() else { throw SwarmbellCompanionError.invalidPairingCode }
    started = true
    let listener = try NWListener(using: swarmbellParameters(invitation.temporary), on: .any)
    self.listener = listener
    listener.service = .init(name: invitation.temporary.serviceName, type: swarmbellServiceType)
    listener.stateUpdateHandler = { [weak self, weak listener] state in
      Task { @MainActor in
        guard let self, let listener, self.listener === listener else { return }
        if case .failed = state { self.fail() }
      }
    }
    listener.newConnectionHandler = { [weak self] connection in
      Task { @MainActor in
        guard let self, self.listener != nil, self.peer == nil, self.expiresAt > Date() else {
          connection.cancel()
          return
        }
        self.accept(connection)
      }
    }
    listener.start(queue: .main)
    let delay = max(0, expiresAt.timeIntervalSinceNow)
    expiry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      if !Task.isCancelled { self?.fail() }
    }
  }

  public func stop() {
    expiry?.cancel()
    expiry = nil
    listener?.cancel()
    listener = nil
    peer?.cancel()
    peer = nil
    exchange = nil
  }

  private func fail() {
    stop()
    onFailure?()
  }

  private func accept(_ connection: NWConnection) {
    peer = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      Task { @MainActor in
        guard let self, let connection, self.peer === connection else { return }
        switch state {
        case .ready:
          guard self.listener != nil else { return }
          guard swarmbellUsesAuthenticatedPSK(connection) else {
            self.fail()
            return
          }
          self.listener?.cancel()
          self.listener = nil
          self.receivePublicKey(connection)
        case .failed, .cancelled, .waiting: self.fail()
        default: break
        }
      }
    }
    connection.start(queue: .main)
  }

  private func receivePublicKey(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 32, maximumLength: 32) {
      [weak self, weak connection] data, _, _, error in
      Task { @MainActor in
        guard let self, let connection, self.peer === connection else { return }
        guard let data, data.count == 32, error == nil, self.expiresAt > Date() else {
          self.fail()
          return
        }
        do {
          let phoneKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: data)
          let exchange = PairingExchange(
            invitation: self.invitation, phoneKey: phoneKey,
            agreement: try self.privateKey.sharedSecretFromKeyAgreement(with: phoneKey))
          self.exchange = exchange
          self.onMatch?(exchange.code)
        } catch { self.fail() }
      }
    }
  }

  /// Only called after explicit local approval. The key never appears on the QR.
  public func approve(_ credential: SwarmbellPairingCredential) throws {
    guard let peer, let exchange, expiresAt > Date() else {
      throw SwarmbellCompanionError.invalidPairingCode
    }
    self.exchange = nil
    let sealed = try exchange.seal(credential)
    peer.send(
      content: sealed,
      contentContext: .finalMessage, isComplete: true,
      completion: .contentProcessed { [weak self, weak peer] error in
        Task { @MainActor in
          guard let self, let peer, self.peer === peer else { return }
          guard error == nil else {
            self.fail()
            return
          }
          self.stop()
          self.onSent?()
        }
      })
  }
}

@MainActor
public final class PairingClient {
  public var onMatch: ((String) -> Void)?
  public var onFailure: (() -> Void)?
  public var onApproved: ((SwarmbellPairingCredential) -> Void)?
  public var onWaiting: (() -> Void)?
  private let invitation: PairingInvitation
  private let privateKey = Curve25519.KeyAgreement.PrivateKey()
  private let exchange: PairingExchange
  private var peer: NWConnection?
  private var expiry: Task<Void, Never>?
  private var started = false
  private var sent = false

  public static func recognizes(_ link: String) -> Bool {
    link.hasPrefix(PairingInvitation.prefix)
  }

  public init(link: String) throws {
    invitation = try PairingInvitation(link: link)
    exchange = PairingExchange(
      invitation: invitation, phoneKey: privateKey.publicKey,
      agreement: try privateKey.sharedSecretFromKeyAgreement(with: invitation.publicKey))
  }

  public func start() {
    guard !started, invitation.expiresAt > Date() else {
      fail()
      return
    }
    started = true
    let connection = NWConnection(
      to: .service(
        name: invitation.temporary.serviceName, type: swarmbellServiceType, domain: "local.",
        interface: nil),
      using: swarmbellParameters(invitation.temporary))
    peer = connection
    let delay = max(0, invitation.expiresAt.timeIntervalSinceNow)
    expiry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      if !Task.isCancelled { self?.fail() }
    }
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      Task { @MainActor in
        guard let self, let connection, self.peer === connection else { return }
        switch state {
        case .ready:
          guard !self.sent else { return }
          guard swarmbellUsesAuthenticatedPSK(connection) else {
            self.fail()
            return
          }
          self.sent = true
          self.sendPublicKey(connection)
        case .waiting:
          // Initial Local Network authorization can briefly put discovery on hold.
          if self.sent { self.fail() } else { self.onWaiting?() }
        case .failed, .cancelled: self.fail()
        default: break
        }
      }
    }
    connection.start(queue: .main)
  }

  public func stop() {
    expiry?.cancel()
    expiry = nil
    peer?.cancel()
    peer = nil
  }

  private func fail() {
    stop()
    onFailure?()
  }

  private func sendPublicKey(_ connection: NWConnection) {
    connection.send(
      content: privateKey.publicKey.rawRepresentation,
      completion: .contentProcessed { [weak self, weak connection] error in
        Task { @MainActor in
          guard let self, let connection, self.peer === connection else { return }
          guard error == nil else {
            self.fail()
            return
          }
          self.onMatch?(self.exchange.code)
          self.receiveCredential(connection)
        }
      })
  }

  private func receiveCredential(_ connection: NWConnection) {
    // Pairing transmits one fixed-size v1 link, a 12-byte nonce and a 16-byte tag.
    let size = invitation.temporary.pairingURL.utf8.count + 28
    connection.receive(minimumIncompleteLength: size, maximumLength: size) {
      [weak self, weak connection] data, _, _, error in
      Task { @MainActor in
        guard let self, let connection, self.peer === connection else { return }
        guard error == nil, let data, data.count == size, self.invitation.expiresAt > Date(),
          let credential = try? self.exchange.open(data)
        else {
          self.fail()
          return
        }
        self.stop()
        self.onApproved?(credential)
      }
    }
  }
}
