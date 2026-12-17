import Foundation

/// Record kinds on the wire (protocol §2).
public enum HostRecordKind: UInt8 {
    case hello = 0x01
    case helloAck = 0x02
    case reject = 0x03
    case sealed = 0x10
}

public struct HostRecord: Equatable {
    public var kind: UInt8
    public var body: Data

    public init(kind: UInt8, body: Data) {
        self.kind = kind
        self.body = body
    }

    public init(_ kind: HostRecordKind, _ body: Data) {
        self.init(kind: kind.rawValue, body: body)
    }

    /// `len: u16 BE || kind || body`.
    public func encoded() -> Data {
        precondition(body.count <= 65534, "record body too large")
        let len = UInt16(body.count + 1)
        var out = Data(capacity: body.count + 3)
        out.append(UInt8(len >> 8))
        out.append(UInt8(len & 0xff))
        out.append(kind)
        out.append(body)
        return out
    }
}

public enum HostFramingError: Error, Equatable {
    case zeroLength
}

/// Accumulates stream bytes and yields complete records with O(1) read-cursor advancement. Chunk boundaries carry no meaning.
public struct HostRecordReader {
    private var buffer = Data()
    private var readOffset: Int = 0

    public init() {}

    public var pendingBytes: Int { buffer.count - readOffset }

    public mutating func append(_ data: Data) {
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        }
        buffer.append(data)
    }

    public mutating func append(bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        }
        buffer.append(base, count: bytes.count)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        readOffset = 0
    }

    public mutating func next() throws -> HostRecord? {
        let avail = buffer.count - readOffset
        guard avail >= 2 else { return nil }
        let start = buffer.startIndex + readOffset
        let len = Int(buffer[start]) << 8 | Int(buffer[start + 1])
        if len == 0 { throw HostFramingError.zeroLength }
        guard avail >= 2 + len else { return nil }
        let kind = buffer[start + 2]
        let body = Data(buffer[(start + 3)..<(start + 2 + len)])
        readOffset += 2 + len
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 65536 && readOffset * 2 >= buffer.count {
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + readOffset))
            readOffset = 0
        }
        return HostRecord(kind: kind, body: body)
    }

    public mutating func drain() throws -> [HostRecord] {
        var out: [HostRecord] = []
        while let r = try next() { out.append(r) }
        return out
    }
}

/// iOS 12-safe canonical JSON encoder (sorted keys + unescaped forward slashes) with thread-local instance reuse.
public enum HostJSON {
    private static let encoderKey = "app.tether.host.json.encoder"

    private static func threadEncoder() -> JSONEncoder {
        let dict = Thread.current.threadDictionary
        if let cached = dict[encoderKey] as? JSONEncoder {
            return cached
        }
        let enc = JSONEncoder()
        if #available(iOS 13.0, *) {
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        } else {
            enc.outputFormatting = [.sortedKeys]
        }
        dict[encoderKey] = enc
        return enc
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let enc = threadEncoder()
        if #available(iOS 13.0, *) {
            return try enc.encode(value)
        } else {
            let raw = try enc.encode(value)
            guard let str = String(data: raw, encoding: .utf8) else { return raw }
            return Data(str.replacingOccurrences(of: "\\/", with: "/").utf8)
        }
    }
}

extension Data {
    public mutating func appendBE(_ v: UInt64) {
        var be = v.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    public mutating func appendBE(_ v: UInt32) {
        append(UInt8((v >> 24) & 0xff))
        append(UInt8((v >> 16) & 0xff))
        append(UInt8((v >> 8) & 0xff))
        append(UInt8(v & 0xff))
    }

    public mutating func appendBE(_ v: UInt16) {
        append(UInt8(v >> 8))
        append(UInt8(v & 0xff))
    }

    public mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xff))
        append(UInt8(v >> 8))
    }

    public func readBE64(at offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(self[startIndex + offset + i]) }
        return v
    }

    public func readBE16(at offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) << 8 | UInt16(self[startIndex + offset + 1])
    }

    public func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | (UInt16(self[startIndex + offset + 1]) << 8)
    }

    public var hex: String { map { String(format: "%02x", $0) }.joined() }

    public init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        self = out
    }

    public func base64URL() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URL s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        guard let d = Data(base64Encoded: t) else { return nil }
        self = d
    }
}

/// Pairing code: `tether://pair?c=<S_P>.<token>.<name>` (1.2+ QR) and `tether1:<S_P>.<token>.<name>` (1.1 form).
public struct HostPairingCode: Equatable {
    public static let prefix = "tether1:"
    public static let linkPrefix = "tether://pair?c="
    public var peripheralKey: Data
    public var token: Data
    public var deviceName: String

    public init(peripheralKey: Data, token: Data, deviceName: String) {
        self.peripheralKey = peripheralKey
        self.token = token
        self.deviceName = deviceName
    }

    public var string: String {
        Self.prefix + peripheralKey.base64URL() + "." + token.base64URL() + "." + Data(deviceName.utf8).base64URL()
    }

    public var link: String {
        Self.linkPrefix + peripheralKey.base64URL() + "." + token.base64URL() + "." + Data(deviceName.utf8).base64URL()
    }

    public static func isPairLink(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("tether://pair?") || t.hasPrefix("tether:pair?") || t.hasPrefix("tether://pair/?")
    }

    public static func parse(_ s: String) -> HostPairingCode? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPairLink(trimmed) {
            guard let q = trimmed.split(separator: "?", maxSplits: 1).last else { return nil }
            for item in q.split(separator: "&") {
                let kv = item.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == "c" {
                    return parseBody(String(kv[1]).removingPercentEncoding ?? String(kv[1]))
                }
            }
            return nil
        }
        guard trimmed.hasPrefix(prefix) else { return nil }
        return parseBody(String(trimmed.dropFirst(prefix.count)))
    }

    private static func parseBody(_ body: String) -> HostPairingCode? {
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let key = Data(base64URL: String(parts[0])), key.count == 65, key.first == 0x04,
              let token = Data(base64URL: String(parts[1])), token.count == 16,
              let nameData = Data(base64URL: String(parts[2])),
              let name = String(data: nameData, encoding: .utf8) else { return nil }
        return HostPairingCode(peripheralKey: key, token: token, deviceName: name)
    }
}

/// G.711 u-law fallback codec (8 kHz, 64 kbps).
public enum HostG711 {
    public static func encode(_ sample: Int16) -> UInt8 {
        let bias: Int32 = 0x84
        let clip: Int32 = 32635
        var s = Int32(sample)
        let sign: Int32 = s < 0 ? 0x80 : 0
        if s < 0 { s = -s }
        if s > clip { s = clip }
        s += bias
        var exponent: Int32 = 7
        var mask: Int32 = 0x4000
        while exponent > 0 && (s & mask) == 0 {
            exponent -= 1
            mask >>= 1
        }
        let mantissa = (s >> (exponent + 3)) & 0x0f
        return UInt8(truncatingIfNeeded: ~(sign | (exponent << 4) | mantissa))
    }

    public static func decode(_ byte: UInt8) -> Int16 {
        let u = Int32(~byte & 0xff)
        let sign = u & 0x80
        let exponent = (u >> 4) & 0x07
        let mantissa = u & 0x0f
        var s = ((mantissa << 3) + 0x84) << exponent
        s -= 0x84
        return Int16(sign != 0 ? -s : s)
    }

    public static func encode(_ pcm: [Int16]) -> Data { Data(pcm.map(encode)) }
    public static func decode(_ data: Data) -> [Int16] { data.map(decode) }
}

/// Normalizes phone numbers and Persian/Arabic-Indic digits.
public enum HostPhoneNumber {
    public static func normalizeDigits(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x06F0...0x06F9: out.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!)
            case 0x0660...0x0669: out.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x0660 + 0x30)!)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public static func digits(_ s: String) -> String {
        normalizeDigits(s).filter { $0.isNumber || $0 == "+" }
    }

    public static func matchKey(_ s: String) -> String {
        let d = digits(s).filter { $0.isNumber }
        return String(d.suffix(9))
    }
}
