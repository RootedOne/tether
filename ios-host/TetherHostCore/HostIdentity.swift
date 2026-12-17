import Foundation
import Security
import UIKit

/// Paired client record stored in Keychain/UserDefaults.
public struct HostPairedClient: Codable, Equatable {
    public var staticKeyHex: String
    public var name: String
    public var kind: String
    public var pairedAt: Date

    public init(staticKey: Data, name: String, kind: String = "iphone", pairedAt: Date = Date()) {
        self.staticKeyHex = staticKey.hex
        self.name = name
        self.kind = kind
        self.pairedAt = pairedAt
    }

    public var staticKey: Data? { Data(hex: staticKeyHex) }
}

/// Manages the host's static P-256 identity key, paired central clients, 5-min pairing token,
/// and 10-min repeat-FIN grace period for the same central (protocol §1 & §3).
public final class HostIdentity {
    public static let pairingTTLSeconds: TimeInterval = 5 * 60
    public static let repeatFinGraceSeconds: TimeInterval = 10 * 60

    private let lock = NSLock()
    private let serviceName: String
    private let defaults: UserDefaults
    private let clientsDefaultsKey: String
    private var cachedStaticKey: HostPrivateKey?

    private struct ActiveToken {
        let token: Data
        let createdAt: Date
        let expiresAt: Date
    }

    private struct GraceEntry {
        let centralKey: Data
        let token: Data
        let expiresAt: Date
    }

    private var activeToken: ActiveToken?
    private var graceEntry: GraceEntry?
    private var pairedClients: [HostPairedClient] = []

    public init(serviceName: String = "app.tether.host.identity",
                defaults: UserDefaults = .standard) {
        self.serviceName = serviceName
        self.defaults = defaults
        self.clientsDefaultsKey = serviceName + ".clients"
        self.loadClients()
    }

    public var deviceDisplayName: String {
        UIDevice.current.name
    }

    public func staticKey() -> HostPrivateKey {
        lock.lock(); defer { lock.unlock() }
        if let cached = cachedStaticKey { return cached }

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: serviceName,
            kSecAttrAccount: "static-p256-raw",
            kSecReturnData: true
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let raw = result as? Data, raw.count == 32,
           let loaded = try? HostPrivateKey(rawRepresentation: raw) {
            cachedStaticKey = loaded
            return loaded
        }

        let fresh = HostPrivateKey()
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: serviceName,
            kSecAttrAccount: "static-p256-raw",
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: fresh.rawRepresentation
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(add as CFDictionary, nil)
        cachedStaticKey = fresh
        return fresh
    }

    /// Generates a fresh 16-byte pairing token valid for 5 minutes and returns its `HostPairingCode`.
    @discardableResult
    public func openPairingWindow(now: Date = Date(), deviceName: String? = nil) -> (code: HostPairingCode, expiresAt: Date) {
        let key = staticKey()
        let token = hostRandomBytes(16)
        let expires = now.addingTimeInterval(Self.pairingTTLSeconds)
        lock.lock()
        activeToken = ActiveToken(token: token, createdAt: now, expiresAt: expires)
        lock.unlock()
        let code = HostPairingCode(peripheralKey: key.publicKeyX963, token: token, deviceName: deviceName ?? deviceDisplayName)
        return (code, expires)
    }

    public func currentPairingCode(now: Date = Date()) -> (code: HostPairingCode, expiresAt: Date)? {
        let key = staticKey()
        lock.lock()
        defer { lock.unlock() }
        guard let active = activeToken, now < active.expiresAt else {
            activeToken = nil
            return nil
        }
        return (HostPairingCode(peripheralKey: key.publicKeyX963, token: active.token, deviceName: deviceDisplayName), active.expiresAt)
    }

    /// Returns the pairing token for `centralStaticKey` if pairing window is open OR within 10-min repeat-FIN grace for the same central.
    public func tokenForPairHello(centralStaticKey: Data, now: Date = Date()) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if let active = activeToken, now < active.expiresAt {
            return active.token
        }
        if let grace = graceEntry, now < grace.expiresAt,
           HostCrypto.constantTimeEqual(grace.centralKey, centralStaticKey) {
            return grace.token
        }
        return nil
    }

    /// Marks pairing complete: persists `centralStaticKey`, consumes active token, and opens 10-min repeat-FIN grace for the same central.
    public func completePairing(centralStaticKey: Data, name: String = "Tether Client", kind: String = "iphone", now: Date = Date()) {
        lock.lock()
        if let active = activeToken {
            graceEntry = GraceEntry(centralKey: centralStaticKey, token: active.token,
                                    expiresAt: now.addingTimeInterval(Self.repeatFinGraceSeconds))
            activeToken = nil
        }
        let hex = centralStaticKey.hex
        if let idx = pairedClients.firstIndex(where: { $0.staticKeyHex == hex }) {
            pairedClients[idx].name = name
            pairedClients[idx].kind = kind
        } else {
            pairedClients.append(HostPairedClient(staticKey: centralStaticKey, name: name, kind: kind, pairedAt: now))
        }
        saveClientsLocked()
        lock.unlock()
    }

    public func updateClientInfo(staticKey: Data, name: String, kind: String) {
        lock.lock()
        let hex = staticKey.hex
        if let idx = pairedClients.firstIndex(where: { $0.staticKeyHex == hex }) {
            pairedClients[idx].name = name
            pairedClients[idx].kind = kind
            saveClientsLocked()
        }
        lock.unlock()
    }

    public func isPaired(centralStaticKey: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let hex = centralStaticKey.hex
        return pairedClients.contains { $0.staticKeyHex == hex }
    }

    public func allPairedClients() -> [HostPairedClient] {
        lock.lock(); defer { lock.unlock() }
        return pairedClients
    }

    public func forgetClient(staticKey: Data) {
        lock.lock()
        let hex = staticKey.hex
        pairedClients.removeAll { $0.staticKeyHex == hex }
        if let grace = graceEntry, HostCrypto.constantTimeEqual(grace.centralKey, staticKey) {
            graceEntry = nil
        }
        saveClientsLocked()
        lock.unlock()
    }

    public func forgetAllClients() {
        lock.lock()
        pairedClients.removeAll()
        graceEntry = nil
        saveClientsLocked()
        lock.unlock()
    }

    private func loadClients() {
        guard let data = defaults.data(forKey: clientsDefaultsKey),
              let list = try? JSONDecoder().decode([HostPairedClient].self, from: data) else { return }
        pairedClients = list
    }

    private func saveClientsLocked() {
        if let data = try? HostJSON.encode(pairedClients) {
            defaults.set(data, forKey: clientsDefaultsKey)
        }
    }
}
