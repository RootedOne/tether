import Foundation

public enum HostHandshakeMode: UInt8 {
    case resume = 0
    case pair = 1
}

public enum HostHandshakeError: Error, Equatable {
    case badVersion
    case badLength
    case badKey
    case rejected(UInt8)
    case finishMismatch
    case unexpectedRecord
}

public enum HostProto {
    public static let version: UInt8 = 1
    public static let thLabel = Data("TETHER-HS-1".utf8)
    public static let hkdfInfo = Data("tether/1 keys".utf8)
    public static let helloLength = 148
    public static let helloAckLength = 82
    public static let channelControl: UInt8 = 0x00
    public static let channelAudio: UInt8 = 0x01
    public static let channelFinish: UInt8 = 0xFF
}

public struct HostSessionKeys: Equatable {
    public let transcriptHash: Data
    public let c2p: Data
    public let p2c: Data
}

/// Pure key schedule (protocol §3).
public enum HostKeySchedule {
    public static func transcriptHash(hello: Data, helloAck: Data) -> Data {
        var input = Data(capacity: HostProto.thLabel.count + hello.count + helloAck.count)
        input.append(HostProto.thLabel)
        input.append(hello)
        input.append(helloAck)
        return HostCrypto.sha256(input)
    }

    public static func derive(dh1: Data, dh2: Data, dh3: Data, psk: Data, th: Data) -> HostSessionKeys {
        var ikm = Data(capacity: dh1.count + dh2.count + dh3.count + psk.count)
        ikm.append(dh1)
        ikm.append(dh2)
        ikm.append(dh3)
        ikm.append(psk)
        let okm = HostCrypto.hkdfSHA256(ikm: ikm, salt: th, info: HostProto.hkdfInfo, length: 64)
        return HostSessionKeys(transcriptHash: th, c2p: Data(okm.prefix(32)), p2c: Data(okm.suffix(32)))
    }
}

public struct HostHelloMessage: Equatable {
    public var version: UInt8 = HostProto.version
    public var mode: HostHandshakeMode
    public var ephemeral: Data
    public var nonce: Data
    public var staticKey: Data

    public init(mode: HostHandshakeMode, ephemeral: Data, nonce: Data, staticKey: Data) {
        self.mode = mode
        self.ephemeral = ephemeral
        self.nonce = nonce
        self.staticKey = staticKey
    }

    public func encoded() -> Data {
        var d = Data([version, mode.rawValue])
        d.append(ephemeral)
        d.append(nonce)
        d.append(staticKey)
        return d
    }

    public static func parse(_ d: Data) throws -> HostHelloMessage {
        guard d.count == HostProto.helloLength else { throw HostHandshakeError.badLength }
        let b = [UInt8](d)
        guard b[0] == HostProto.version else { throw HostHandshakeError.badVersion }
        guard let mode = HostHandshakeMode(rawValue: b[1]) else { throw HostHandshakeError.badLength }
        return HostHelloMessage(mode: mode, ephemeral: Data(b[2..<67]), nonce: Data(b[67..<83]),
                                staticKey: Data(b[83..<148]))
    }
}

public struct HostHelloAckMessage: Equatable {
    public var version: UInt8 = HostProto.version
    public var ephemeral: Data
    public var nonce: Data

    public init(ephemeral: Data, nonce: Data) {
        self.ephemeral = ephemeral
        self.nonce = nonce
    }

    public func encoded() -> Data {
        var d = Data([version])
        d.append(ephemeral)
        d.append(nonce)
        return d
    }

    public static func parse(_ d: Data) throws -> HostHelloAckMessage {
        guard d.count == HostProto.helloAckLength else { throw HostHandshakeError.badLength }
        let b = [UInt8](d)
        guard b[0] == HostProto.version else { throw HostHandshakeError.badVersion }
        return HostHelloAckMessage(ephemeral: Data(b[1..<66]), nonce: Data(b[66..<82]))
    }
}

/// Peripheral (SIM-Host) side of the Tether v1 handshake.
public final class HostPeripheralHandshake {
    private let staticKey: HostPrivateKey
    private let ephemeral: HostPrivateKey
    private let nonce: Data
    public private(set) var hello: HostHelloMessage?
    public private(set) var keys: HostSessionKeys?
    private var session: HostSecureSession?

    public init(staticKey: HostPrivateKey,
                ephemeral: HostPrivateKey = HostPrivateKey(),
                nonce: Data = hostRandomBytes(16)) {
        self.staticKey = staticKey
        self.ephemeral = ephemeral
        self.nonce = nonce
    }

    /// Handles incoming HELLO.
    /// - Parameters:
    ///   - isPaired: returns true if the given central static key is already paired.
    ///   - pairingToken: returns the active 16-byte pairing token for this central static key (including 10-min repeat-FIN grace).
    public func receiveHello(_ record: HostRecord,
                             isPaired: (Data) -> Bool,
                             pairingToken: (Data) -> Data?) throws -> HostRecord {
        guard record.kind == HostRecordKind.hello.rawValue else { throw HostHandshakeError.unexpectedRecord }
        let h: HostHelloMessage
        do { h = try HostHelloMessage.parse(record.body) } catch HostHandshakeError.badVersion {
            return HostRecord(.reject, Data([1]))
        }
        hello = h
        let psk: Data
        switch h.mode {
        case .resume:
            guard isPaired(h.staticKey) else { return HostRecord(.reject, Data([2])) }
            psk = Data()
        case .pair:
            guard let token = pairingToken(h.staticKey) else { return HostRecord(.reject, Data([3])) }
            psk = token
        }
        let ack = HostHelloAckMessage(ephemeral: ephemeral.publicKeyX963, nonce: nonce).encoded()
        let dh1 = try ephemeral.ecdh(peerPublicX963: h.ephemeral)
        let dh2 = try staticKey.ecdh(peerPublicX963: h.ephemeral)
        let dh3 = try ephemeral.ecdh(peerPublicX963: h.staticKey)
        let th = HostKeySchedule.transcriptHash(hello: record.body, helloAck: ack)
        let k = HostKeySchedule.derive(dh1: dh1, dh2: dh2, dh3: dh3, psk: psk, th: th)
        keys = k
        session = HostSecureSession(sendKey: k.p2c, recvKey: k.c2p)
        return HostRecord(.helloAck, ack)
    }

    /// Convenience overload matching single-paired-key vector tests.
    public func receiveHello(_ record: HostRecord, paired: Data?, token: Data?) throws -> HostRecord {
        try receiveHello(record, isPaired: { paired == $0 }, pairingToken: { _ in token })
    }

    public func receiveFinish(_ record: HostRecord) throws -> (HostSecureSession, HostRecord) {
        guard let session = session, let keys = keys else { throw HostHandshakeError.unexpectedRecord }
        let (ch, payload) = try session.open(record)
        guard ch == HostProto.channelFinish, HostCrypto.constantTimeEqual(payload, keys.transcriptHash) else {
            throw HostHandshakeError.finishMismatch
        }
        let reply = try session.seal(channel: HostProto.channelFinish, keys.transcriptHash)
        return (session, reply)
    }
}

/// Central-side handshake helper (used in on-device self-tests and benchmarks).
public final class HostCentralHandshake {
    public let mode: HostHandshakeMode
    private let staticKey: HostPrivateKey
    private let ephemeral: HostPrivateKey
    private let peerStatic: Data
    private let psk: Data
    private let nonce: Data
    public private(set) var helloBody = Data()
    public private(set) var keys: HostSessionKeys?

    public init(staticKey: HostPrivateKey, peerStatic: Data, token: Data?,
                ephemeral: HostPrivateKey = HostPrivateKey(), nonce: Data = hostRandomBytes(16)) {
        self.staticKey = staticKey
        self.ephemeral = ephemeral
        self.peerStatic = peerStatic
        self.psk = token ?? Data()
        self.mode = token == nil ? .resume : .pair
        self.nonce = nonce
    }

    public func hello() -> HostRecord {
        let msg = HostHelloMessage(mode: mode, ephemeral: ephemeral.publicKeyX963,
                                   nonce: nonce, staticKey: staticKey.publicKeyX963)
        helloBody = msg.encoded()
        return HostRecord(.hello, helloBody)
    }

    public func receive(_ record: HostRecord) throws -> (HostSecureSession, HostRecord) {
        if record.kind == HostRecordKind.reject.rawValue {
            throw HostHandshakeError.rejected(record.body.first ?? 0)
        }
        guard record.kind == HostRecordKind.helloAck.rawValue else { throw HostHandshakeError.unexpectedRecord }
        let ack = try HostHelloAckMessage.parse(record.body)
        let dh1 = try ephemeral.ecdh(peerPublicX963: ack.ephemeral)
        let dh2 = try ephemeral.ecdh(peerPublicX963: peerStatic)
        let dh3 = try staticKey.ecdh(peerPublicX963: ack.ephemeral)
        let th = HostKeySchedule.transcriptHash(hello: helloBody, helloAck: record.body)
        let k = HostKeySchedule.derive(dh1: dh1, dh2: dh2, dh3: dh3, psk: psk, th: th)
        keys = k
        let session = HostSecureSession(sendKey: k.c2p, recvKey: k.p2c)
        let fin = try session.seal(channel: HostProto.channelFinish, th)
        return (session, fin)
    }

    public static func verifyFinish(_ session: HostSecureSession, keys: HostSessionKeys, record: HostRecord) throws {
        if record.kind == HostRecordKind.reject.rawValue {
            throw HostHandshakeError.rejected(record.body.first ?? 0)
        }
        let (ch, payload) = try session.open(record)
        guard ch == HostProto.channelFinish, HostCrypto.constantTimeEqual(payload, keys.transcriptHash) else {
            throw HostHandshakeError.finishMismatch
        }
    }
}
