import Foundation
import Security
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum HostCryptoError: Error, Equatable {
    case randomFailed
    case badKey
    case ecdhFailed
    case aesFailed
    case authFailed
}

public enum HostSessionError: Error, Equatable {
    case notSealed
    case tooShort
    case counterMismatch(expected: UInt64, got: UInt64)
    case authFailed
    case exhausted
}

/// Cryptographic random bytes via Security.framework `SecRandomCopyBytes` (iOS 12–27).
public func hostRandomBytes(_ n: Int) -> Data {
    guard n > 0 else { return Data() }
    var buf = Data(count: n)
    let rc = buf.withUnsafeMutableBytes { raw -> Int32 in
        guard let base = raw.baseAddress else { return errSecParam }
        return SecRandomCopyBytes(kSecRandomDefault, n, base)
    }
    if rc == errSecSuccess { return buf }
    var g = SystemRandomNumberGenerator()
    return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
}

/// Unified crypto facade using CryptoKit on iOS 13+ and LegacyCrypto (Security.framework + CommonCrypto + 4-bit Shoup GHASH) on iOS 12.
public enum HostCrypto {
    /// When `true`, forces the iOS 12 `LegacyCrypto` implementation even on iOS 13+ (used by self-tests & benchmarks).
    public static var forceLegacyCrypto: Bool = false

    @inline(__always)
    static var useCryptoKit: Bool {
        if forceLegacyCrypto { return false }
        #if canImport(CryptoKit)
        if #available(iOS 13.0, *) { return true }
        #endif
        return false
    }

    public static func sha256(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        if useCryptoKit, #available(iOS 13.0, *) {
            return Data(SHA256.hash(data: data))
        }
        #endif
        return LegacyCrypto.sha256(data)
    }

    public static func hmacSHA256(key: Data, data: Data) -> Data {
        #if canImport(CryptoKit)
        if useCryptoKit, #available(iOS 13.0, *) {
            let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
            return Data(mac)
        }
        #endif
        return LegacyCrypto.hmacSHA256(key: key, data: data)
    }

    public static func hkdfSHA256(ikm: Data, salt: Data, info: Data, length: Int) -> Data {
        #if canImport(CryptoKit)
        if useCryptoKit, #available(iOS 14.0, *) {
            let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm),
                                             salt: salt, info: info, outputByteCount: length)
            return key.withUnsafeBytes { Data($0) }
        }
        #endif
        return LegacyCrypto.hkdfSHA256(ikm: ikm, salt: salt, info: info, length: length)
    }

    public static func aes256GCMSeal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> (ciphertext: Data, tag: Data) {
        #if canImport(CryptoKit)
        if useCryptoKit, #available(iOS 13.0, *) {
            let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key),
                                       nonce: try AES.GCM.Nonce(data: nonce),
                                       authenticating: aad)
            return (box.ciphertext, box.tag)
        }
        #endif
        return try LegacyCrypto.aes256GCMSeal(key: key, nonce: nonce, plaintext: plaintext, aad: aad)
    }

    public static func aes256GCMOpen(key: Data, nonce: Data, ciphertext: Data, tag: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
        if useCryptoKit, #available(iOS 13.0, *) {
            do {
                let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nonce),
                                                ciphertext: ciphertext, tag: tag)
                return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
            } catch {
                throw HostCryptoError.authFailed
            }
        }
        #endif
        return try LegacyCrypto.aes256GCMOpen(key: key, nonce: nonce, ciphertext: ciphertext, tag: tag, aad: aad)
    }

    @inline(__always)
    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[a.startIndex + i] ^ b[b.startIndex + i]
        }
        return diff == 0
    }

    @inline(__always)
    static func constantTimeEqual16(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>) -> Bool {
        var diff: UInt8 = 0
        for i in 0..<16 {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

/// NIST P-256 key-agreement private key backed by cached CryptoKit `P256.KeyAgreement.PrivateKey` on iOS 13+
/// and Security.framework `SecKey` on iOS 12.
public final class HostPrivateKey {
    public let rawRepresentation: Data
    public let publicKeyX963: Data
    private var legacySecKey: SecKey?
    /// Stores `P256.KeyAgreement.PrivateKey` on iOS 13+ (type-erased as `Any?` for iOS 12 ABI safety).
    private var cachedCryptoKitKey: Any?

    public init() {
        #if canImport(CryptoKit)
        if !HostCrypto.forceLegacyCrypto, #available(iOS 13.0, *) {
            let k = P256.KeyAgreement.PrivateKey()
            self.rawRepresentation = k.rawRepresentation
            self.publicKeyX963 = k.publicKey.x963Representation
            self.cachedCryptoKitKey = k
            return
        }
        #endif
        if let pair = try? LegacyCrypto.generateP256Key() {
            self.rawRepresentation = pair.rawPrivate
            self.publicKeyX963 = pair.publicX963
            self.legacySecKey = pair.secKey
        } else {
            let priv = hostRandomBytes(32)
            self.rawRepresentation = priv
            let pub = LegacyP256.publicKeyFromPrivate(priv)
            self.publicKeyX963 = pub
            self.legacySecKey = try? LegacyCrypto.makeP256PrivateSecKey(rawPrivate: priv, publicX963: pub)
        }
    }

    public init(rawRepresentation: Data, publicKeyX963: Data? = nil) throws {
        guard rawRepresentation.count == 32 else { throw HostCryptoError.badKey }
        self.rawRepresentation = rawRepresentation
        #if canImport(CryptoKit)
        if !HostCrypto.forceLegacyCrypto, #available(iOS 13.0, *) {
            let k = try P256.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation)
            self.publicKeyX963 = k.publicKey.x963Representation
            self.cachedCryptoKitKey = k
            return
        }
        #endif
        let pub = publicKeyX963 ?? LegacyP256.publicKeyFromPrivate(rawRepresentation)
        guard pub.count == 65, pub.first == 0x04 else { throw HostCryptoError.badKey }
        self.publicKeyX963 = pub
        self.legacySecKey = try LegacyCrypto.makeP256PrivateSecKey(rawPrivate: rawRepresentation, publicX963: pub)
    }

    public func ecdh(peerPublicX963: Data) throws -> Data {
        guard peerPublicX963.count == 65, peerPublicX963.first == 0x04 else { throw HostCryptoError.badKey }
        #if canImport(CryptoKit)
        if !HostCrypto.forceLegacyCrypto, #available(iOS 13.0, *) {
            let priv: P256.KeyAgreement.PrivateKey
            if let cached = cachedCryptoKitKey as? P256.KeyAgreement.PrivateKey {
                priv = cached
            } else {
                guard let created = try? P256.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation) else {
                    throw HostCryptoError.badKey
                }
                cachedCryptoKitKey = created
                priv = created
            }
            guard let pub = try? P256.KeyAgreement.PublicKey(x963Representation: peerPublicX963) else {
                throw HostCryptoError.badKey
            }
            let secret = try priv.sharedSecretFromKeyAgreement(with: pub)
            return secret.withUnsafeBytes { Data($0) }
        }
        #endif
        let secKey: SecKey
        if let cached = legacySecKey {
            secKey = cached
        } else {
            secKey = try LegacyCrypto.makeP256PrivateSecKey(rawPrivate: rawRepresentation, publicX963: publicKeyX963)
            legacySecKey = secKey
        }
        return try LegacyCrypto.ecdh(privateKey: secKey, peerPublicX963: peerPublicX963)
    }
}

/// Reusable AES-256-GCM context for iOS 12 `LegacyCrypto` using a persistent `CCCryptorRef`,
/// 4-bit Shoup GHASH lookup table, reusable scratch buffers, and `UInt64` word-width CTR XOR.
final class LegacyGCMContext {
    private static let r4: [UInt16] = [
        0x0000, 0x1c20, 0x3840, 0x2460, 0x7080, 0x6ca0, 0x48c0, 0x54e0,
        0xe100, 0xfd20, 0xd940, 0xc560, 0x9180, 0x8da0, 0xa9c0, 0xb5e0
    ]

    private var cryptor: CCCryptorRef?
    private var hTable: [(UInt64, UInt64)]
    private var counterScratch: [UInt8] = []
    private var keystreamScratch: [UInt8] = []

    init(key: Data) throws {
        guard key.count == 32 else { throw HostCryptoError.aesFailed }
        var ref: CCCryptorRef?
        let status = key.withUnsafeBytes { raw -> CCCryptorStatus in
            guard let base = raw.baseAddress else { return CCCryptorStatus(kCCParamError) }
            return CCCryptorCreate(CCOperation(kCCEncrypt),
                                   CCAlgorithm(kCCAlgorithmAES),
                                   CCOptions(kCCOptionECBMode),
                                   base, 32, nil, &ref)
        }
        guard status == kCCSuccess, let created = ref else {
            throw HostCryptoError.aesFailed
        }
        self.cryptor = created

        // Precompute H = AES_ECB(K, 0^128) and build 16-entry 4-bit Shoup table
        var zero = [UInt8](repeating: 0, count: 16)
        var hBlock = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let hStatus = CCCryptorUpdate(created, &zero, 16, &hBlock, 16, &moved)
        guard hStatus == kCCSuccess && moved == 16 else {
            CCCryptorRelease(created)
            self.cryptor = nil
            throw HostCryptoError.aesFailed
        }

        let hHi = Self.readUInt64BE(hBlock, offset: 0)
        let hLo = Self.readUInt64BE(hBlock, offset: 8)
        let t8 = (hHi, hLo)
        let t4 = Self.mulX(t8)
        let t2 = Self.mulX(t4)
        let t1 = Self.mulX(t2)

        var table = [(UInt64, UInt64)](repeating: (0, 0), count: 16)
        for i in 1..<16 {
            var hi: UInt64 = 0
            var lo: UInt64 = 0
            if (i & 8) != 0 { hi ^= t8.0; lo ^= t8.1 }
            if (i & 4) != 0 { hi ^= t4.0; lo ^= t4.1 }
            if (i & 2) != 0 { hi ^= t2.0; lo ^= t2.1 }
            if (i & 1) != 0 { hi ^= t1.0; lo ^= t1.1 }
            table[i] = (hi, lo)
        }
        self.hTable = table
    }

    deinit {
        if let ref = cryptor {
            CCCryptorRelease(ref)
        }
    }

    @inline(__always)
    private static func mulX(_ v: (UInt64, UInt64)) -> (UInt64, UInt64) {
        let lsb = v.1 & 1
        let lo = (v.1 >> 1) | ((v.0 & 1) << 63)
        var hi = v.0 >> 1
        if lsb != 0 { hi ^= 0xE100_0000_0000_0000 }
        return (hi, lo)
    }

    @inline(__always)
    private static func readUInt64BE(_ bytes: [UInt8], offset: Int) -> UInt64 {
        (UInt64(bytes[offset]) << 56) |
        (UInt64(bytes[offset + 1]) << 48) |
        (UInt64(bytes[offset + 2]) << 40) |
        (UInt64(bytes[offset + 3]) << 32) |
        (UInt64(bytes[offset + 4]) << 24) |
        (UInt64(bytes[offset + 5]) << 16) |
        (UInt64(bytes[offset + 6]) << 8) |
        UInt64(bytes[offset + 7])
    }

    @inline(__always)
    private static func readUInt64BE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt64 {
        (UInt64(ptr[offset]) << 56) |
        (UInt64(ptr[offset + 1]) << 48) |
        (UInt64(ptr[offset + 2]) << 40) |
        (UInt64(ptr[offset + 3]) << 32) |
        (UInt64(ptr[offset + 4]) << 24) |
        (UInt64(ptr[offset + 5]) << 16) |
        (UInt64(ptr[offset + 6]) << 8) |
        UInt64(ptr[offset + 7])
    }

    @inline(__always)
    private func mulH(xHi: UInt64, xLo: UInt64) -> (UInt64, UInt64) {
        let tbl = hTable
        let r4 = Self.r4
        var (zHi, zLo) = tbl[Int(xLo & 0xF)]

        var shift = 4
        while shift < 64 {
            let rem = Int(zLo & 0xF)
            zLo = (zLo >> 4) | (zHi << 60)
            zHi = (zHi >> 4) ^ (UInt64(r4[rem]) << 48)
            let e = tbl[Int((xLo >> shift) & 0xF)]
            zHi ^= e.0
            zLo ^= e.1
            shift += 4
        }

        shift = 0
        while shift < 64 {
            let rem = Int(zLo & 0xF)
            zLo = (zLo >> 4) | (zHi << 60)
            zHi = (zHi >> 4) ^ (UInt64(r4[rem]) << 48)
            let e = tbl[Int((xHi >> shift) & 0xF)]
            zHi ^= e.0
            zLo ^= e.1
            shift += 4
        }
        return (zHi, zLo)
    }

    @inline(__always)
    private func absorb(ptr: UnsafePointer<UInt8>?, count: Int, yHi: inout UInt64, yLo: inout UInt64) {
        guard let ptr = ptr, count > 0 else { return }
        var idx = 0
        let full = count & ~15
        while idx < full {
            yHi ^= Self.readUInt64BE(ptr, offset: idx)
            yLo ^= Self.readUInt64BE(ptr, offset: idx + 8)
            (yHi, yLo) = mulH(xHi: yHi, xLo: yLo)
            idx += 16
        }
        if idx < count {
            var bHi: UInt64 = 0
            var bLo: UInt64 = 0
            let rem = count - idx
            let first = min(rem, 8)
            for i in 0..<first {
                bHi |= UInt64(ptr[idx + i]) << UInt64((7 - i) * 8)
            }
            if rem > 8 {
                for i in 8..<rem {
                    bLo |= UInt64(ptr[idx + i]) << UInt64((15 - i) * 8)
                }
            }
            yHi ^= bHi
            yLo ^= bLo
            (yHi, yLo) = mulH(xHi: yHi, xLo: yLo)
        }
    }

    private func computeTag(aadPtr: UnsafePointer<UInt8>?, aadCount: Int,
                            ctPtr: UnsafePointer<UInt8>?, ctCount: Int,
                            s0Ptr: UnsafePointer<UInt8>,
                            outTag: UnsafeMutablePointer<UInt8>) {
        var yHi: UInt64 = 0
        var yLo: UInt64 = 0
        absorb(ptr: aadPtr, count: aadCount, yHi: &yHi, yLo: &yLo)
        absorb(ptr: ctPtr, count: ctCount, yHi: &yHi, yLo: &yLo)
        yHi ^= UInt64(aadCount) * 8
        yLo ^= UInt64(ctCount) * 8
        (yHi, yLo) = mulH(xHi: yHi, xLo: yLo)

        let s0Hi = Self.readUInt64BE(s0Ptr, offset: 0)
        let s0Lo = Self.readUInt64BE(s0Ptr, offset: 8)
        let tHi = (yHi ^ s0Hi).bigEndian
        let tLo = (yLo ^ s0Lo).bigEndian
        withUnsafeBytes(of: tHi) { src in
            if let base = src.baseAddress { memcpy(outTag, base, 8) }
        }
        withUnsafeBytes(of: tLo) { src in
            if let base = src.baseAddress { memcpy(outTag.advanced(by: 8), base, 8) }
        }
    }

    private func generateKeystream(noncePtr: UnsafePointer<UInt8>, byteCount: Int) throws {
        guard let ref = cryptor else { throw HostCryptoError.aesFailed }
        let numDataBlocks = (byteCount + 15) / 16
        let totalBytes = (1 + numDataBlocks) * 16 // Block 0 = J0 (for S0), Block 1.. = GCTR keystream

        if counterScratch.count < totalBytes {
            counterScratch = [UInt8](repeating: 0, count: totalBytes)
            keystreamScratch = [UInt8](repeating: 0, count: totalBytes)
        }

        // Fill J0 = nonce(12) || 0x00000001 and subsequent counter blocks
        counterScratch.withUnsafeMutableBufferPointer { cbuf in
            guard let base = cbuf.baseAddress else { return }
            var ctr: UInt32 = 1
            for b in 0...numDataBlocks {
                let dst = base.advanced(by: b * 16)
                memcpy(dst, noncePtr, 12)
                dst[12] = UInt8((ctr >> 24) & 0xff)
                dst[13] = UInt8((ctr >> 16) & 0xff)
                dst[14] = UInt8((ctr >> 8) & 0xff)
                dst[15] = UInt8(ctr & 0xff)
                ctr &+= 1
            }
        }

        var moved = 0
        let status = CCCryptorUpdate(ref, &counterScratch, totalBytes, &keystreamScratch, totalBytes, &moved)
        guard status == kCCSuccess && moved == totalBytes else {
            throw HostCryptoError.aesFailed
        }
    }

    @inline(__always)
    private static func xorWords(dst: UnsafeMutablePointer<UInt8>,
                                 src: UnsafePointer<UInt8>,
                                 ks: UnsafePointer<UInt8>,
                                 count: Int) {
        var i = 0
        let wordEnd = count & ~7
        while i < wordEnd {
            var a: UInt64 = 0
            var b: UInt64 = 0
            memcpy(&a, src.advanced(by: i), 8)
            memcpy(&b, ks.advanced(by: i), 8)
            var x = a ^ b
            memcpy(dst.advanced(by: i), &x, 8)
            i += 8
        }
        while i < count {
            dst[i] = src[i] ^ ks[i]
            i += 1
        }
    }

    func seal(noncePtr: UnsafePointer<UInt8>,
              plaintextPtr: UnsafePointer<UInt8>?, plaintextCount: Int,
              aadPtr: UnsafePointer<UInt8>?, aadCount: Int,
              outCiphertext: UnsafeMutablePointer<UInt8>?,
              outTag: UnsafeMutablePointer<UInt8>) throws {
        try generateKeystream(noncePtr: noncePtr, byteCount: plaintextCount)
        keystreamScratch.withUnsafeBufferPointer { ksBuf in
            guard let ksBase = ksBuf.baseAddress else { return }
            if plaintextCount > 0, let pt = plaintextPtr, let ct = outCiphertext {
                Self.xorWords(dst: ct, src: pt, ks: ksBase.advanced(by: 16), count: plaintextCount)
            }
            computeTag(aadPtr: aadPtr, aadCount: aadCount,
                       ctPtr: outCiphertext.map { UnsafePointer($0) }, ctCount: plaintextCount,
                       s0Ptr: ksBase, outTag: outTag)
        }
    }

    /// Seals `[channel] || payload` directly into `outCiphertext` (length `1 + payloadCount`) and `outTag` (16 bytes) without intermediate plaintext allocation.
    func sealChannelPayload(noncePtr: UnsafePointer<UInt8>,
                            channel: UInt8,
                            payloadPtr: UnsafePointer<UInt8>?, payloadCount: Int,
                            aadPtr: UnsafePointer<UInt8>?, aadCount: Int,
                            outCiphertext: UnsafeMutablePointer<UInt8>,
                            outTag: UnsafeMutablePointer<UInt8>) throws {
        let totalLen = 1 + payloadCount
        try generateKeystream(noncePtr: noncePtr, byteCount: totalLen)
        keystreamScratch.withUnsafeBufferPointer { ksBuf in
            guard let ksBase = ksBuf.baseAddress else { return }
            let ksData = ksBase.advanced(by: 16)
            outCiphertext[0] = channel ^ ksData[0]
            if payloadCount > 0, let p = payloadPtr {
                Self.xorWords(dst: outCiphertext.advanced(by: 1), src: p, ks: ksData.advanced(by: 1), count: payloadCount)
            }
            computeTag(aadPtr: aadPtr, aadCount: aadCount,
                       ctPtr: UnsafePointer(outCiphertext), ctCount: totalLen,
                       s0Ptr: ksBase, outTag: outTag)
        }
    }

    func open(noncePtr: UnsafePointer<UInt8>,
              ciphertextPtr: UnsafePointer<UInt8>?, ciphertextCount: Int,
              tagPtr: UnsafePointer<UInt8>,
              aadPtr: UnsafePointer<UInt8>?, aadCount: Int,
              outPlaintext: UnsafeMutablePointer<UInt8>?) throws {
        try generateKeystream(noncePtr: noncePtr, byteCount: ciphertextCount)
        var expectedTag = (UInt64(0), UInt64(0))
        let tagValid: Bool = keystreamScratch.withUnsafeBufferPointer { ksBuf in
            guard let ksBase = ksBuf.baseAddress else { return false }
            let ok = withUnsafeMutableBytes(of: &expectedTag) { tagRaw -> Bool in
                guard let tBase = tagRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
                computeTag(aadPtr: aadPtr, aadCount: aadCount,
                           ctPtr: ciphertextPtr, ctCount: ciphertextCount,
                           s0Ptr: ksBase, outTag: tBase)
                return HostCrypto.constantTimeEqual16(UnsafePointer(tBase), tagPtr)
            }
            if ok, ciphertextCount > 0, let ct = ciphertextPtr, let pt = outPlaintext {
                Self.xorWords(dst: pt, src: ct, ks: ksBase.advanced(by: 16), count: ciphertextCount)
            }
            return ok
        }
        guard tagValid else { throw HostCryptoError.authFailed }
    }
}

/// Complete iOS 12 crypto implementation using Security.framework + CommonCrypto + 4-bit Shoup GHASH.
public enum LegacyCrypto {
    public static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA256(raw.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }

    public static func hmacSHA256(key: Data, data: Data) -> Data {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        key.withUnsafeBytes { keyRaw in
            data.withUnsafeBytes { dataRaw in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256),
                       keyRaw.baseAddress, key.count,
                       dataRaw.baseAddress, data.count,
                       &mac)
            }
        }
        return Data(mac)
    }

    /// RFC 5869 HKDF-SHA256.
    public static func hkdfSHA256(ikm: Data, salt: Data, info: Data, length: Int) -> Data {
        let actualSalt = salt.isEmpty ? Data(repeating: 0, count: 32) : salt
        let prk = hmacSHA256(key: actualSalt, data: ikm)
        var okm = Data(capacity: length)
        var t = Data()
        var counter: UInt8 = 1
        while okm.count < length {
            var input = Data(capacity: t.count + info.count + 1)
            input.append(t)
            input.append(info)
            input.append(counter)
            t = hmacSHA256(key: prk, data: input)
            okm.append(t)
            counter &+= 1
        }
        return okm.prefix(length)
    }

    public static func generateP256Key() throws -> (secKey: SecKey, rawPrivate: Data, publicX963: Data) {
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err) else {
            throw HostCryptoError.badKey
        }
        guard let ext = SecKeyCopyExternalRepresentation(key, &err) as Data?, ext.count == 97 else {
            throw HostCryptoError.badKey
        }
        let pub = Data(ext.prefix(65))
        let priv = Data(ext.suffix(32))
        return (key, priv, pub)
    }

    public static func makeP256PrivateSecKey(rawPrivate: Data, publicX963: Data) throws -> SecKey {
        guard rawPrivate.count == 32, publicX963.count == 65, publicX963.first == 0x04 else {
            throw HostCryptoError.badKey
        }
        var x963Private = Data(capacity: 97)
        x963Private.append(publicX963)
        x963Private.append(rawPrivate)
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(x963Private as CFData, attrs as CFDictionary, &err) else {
            throw HostCryptoError.badKey
        }
        return key
    }

    public static func ecdh(privateKey: SecKey, peerPublicX963: Data) throws -> Data {
        guard peerPublicX963.count == 65, peerPublicX963.first == 0x04 else {
            throw HostCryptoError.badKey
        }
        let pubAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 256
        ]
        var err: Unmanaged<CFError>?
        guard let peerPub = SecKeyCreateWithData(peerPublicX963 as CFData, pubAttrs as CFDictionary, &err) else {
            throw HostCryptoError.badKey
        }
        let params: [CFString: Any] = [:]
        guard let secret = SecKeyCopyKeyExchangeResult(privateKey, .ecdhKeyExchangeStandard, peerPub, params as CFDictionary, &err) as Data?,
              secret.count == 32 else {
            throw HostCryptoError.ecdhFailed
        }
        return secret
    }

    public static func aes256GCMSeal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> (ciphertext: Data, tag: Data) {
        guard key.count == 32, nonce.count == 12 else { throw HostCryptoError.aesFailed }
        let ctx = try LegacyGCMContext(key: key)
        var ct = Data(count: plaintext.count)
        var tag = Data(count: 16)
        try nonce.withUnsafeBytes { nRaw in
            try plaintext.withUnsafeBytes { pRaw in
                try aad.withUnsafeBytes { aRaw in
                    try ct.withUnsafeMutableBytes { ctRaw in
                        try tag.withUnsafeMutableBytes { tRaw in
                            guard let nPtr = nRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  let tPtr = tRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                throw HostCryptoError.aesFailed
                            }
                            try ctx.seal(
                                noncePtr: nPtr,
                                plaintextPtr: pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                plaintextCount: plaintext.count,
                                aadPtr: aRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                aadCount: aad.count,
                                outCiphertext: ctRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                outTag: tPtr
                            )
                        }
                    }
                }
            }
        }
        return (ct, tag)
    }

    public static func aes256GCMOpen(key: Data, nonce: Data, ciphertext: Data, tag: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12, tag.count == 16 else { throw HostCryptoError.authFailed }
        let ctx = try LegacyGCMContext(key: key)
        var pt = Data(count: ciphertext.count)
        try nonce.withUnsafeBytes { nRaw in
            try ciphertext.withUnsafeBytes { cRaw in
                try tag.withUnsafeBytes { tRaw in
                    try aad.withUnsafeBytes { aRaw in
                        try pt.withUnsafeMutableBytes { pRaw in
                            guard let nPtr = nRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  let tPtr = tRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                throw HostCryptoError.authFailed
                            }
                            try ctx.open(
                                noncePtr: nPtr,
                                ciphertextPtr: cRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                ciphertextCount: ciphertext.count,
                                tagPtr: tPtr,
                                aadPtr: aRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                aadCount: aad.count,
                                outPlaintext: pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                            )
                        }
                    }
                }
            }
        }
        return pt
    }
}

/// Pure-Swift NIST P-256 base-point scalar multiplication (`d * G`) so iOS 12 `LegacyCrypto` can construct
/// full 97-byte X9.63 `SecKey` instances from a raw 32-byte private key without CryptoKit.
enum LegacyP256 {
    private struct U256: Equatable {
        var v0: UInt64
        var v1: UInt64
        var v2: UInt64
        var v3: UInt64

        static let zero = U256(v0: 0, v1: 0, v2: 0, v3: 0)
        static let one  = U256(v0: 1, v1: 0, v2: 0, v3: 0)

        static let p = U256(
            v0: 0xFFFF_FFFF_FFFF_FFFF,
            v1: 0x0000_0000_FFFF_FFFF,
            v2: 0x0000_0000_0000_0000,
            v3: 0xFFFF_FFFF_0000_0001
        )
        static let pMinus2 = U256(
            v0: 0xFFFF_FFFF_FFFF_FFFD,
            v1: 0x0000_0000_FFFF_FFFF,
            v2: 0x0000_0000_0000_0000,
            v3: 0xFFFF_FFFF_0000_0001
        )
        static let gx = U256(
            v0: 0xF4A1_3945_D898_C296,
            v1: 0x7703_7D81_2DEB_33A0,
            v2: 0xF8BC_E6E5_63A4_40F2,
            v3: 0x6B17_D1F2_E12C_4247
        )
        static let gy = U256(
            v0: 0xCBB6_4068_37BF_51F5,
            v1: 0x2BCE_3357_6B31_5ECE,
            v2: 0x8EE7_EB4A_7C0F_9E16,
            v3: 0x4FE3_42E2_FE1A_7F9B
        )

        var isZero: Bool { (v0 | v1 | v2 | v3) == 0 }

        static func >= (lhs: U256, rhs: U256) -> Bool {
            if lhs.v3 != rhs.v3 { return lhs.v3 > rhs.v3 }
            if lhs.v2 != rhs.v2 { return lhs.v2 > rhs.v2 }
            if lhs.v1 != rhs.v1 { return lhs.v1 > rhs.v1 }
            return lhs.v0 >= rhs.v0
        }

        func bit(_ index: Int) -> Bool {
            let limb = index / 64
            let shift = index % 64
            let val: UInt64
            switch limb {
            case 0: val = v0
            case 1: val = v1
            case 2: val = v2
            default: val = v3
            }
            return ((val >> shift) & 1) != 0
        }

        static func fromBEData(_ d: Data) -> U256 {
            let b = [UInt8](d)
            func read(_ off: Int) -> UInt64 {
                var x: UInt64 = 0
                for i in 0..<8 { x = (x << 8) | UInt64(b[off + i]) }
                return x
            }
            return U256(v0: read(24), v1: read(16), v2: read(8), v3: read(0))
        }

        func toBEData() -> Data {
            var d = Data(capacity: 32)
            d.appendBE(v3); d.appendBE(v2); d.appendBE(v1); d.appendBE(v0)
            return d
        }
    }

    private static func rawAdd(_ a: U256, _ b: U256) -> (U256, Bool) {
        let (s0, c0) = a.v0.addingReportingOverflow(b.v0)
        let (s1a, c1a) = a.v1.addingReportingOverflow(b.v1)
        let (s1, c1b) = s1a.addingReportingOverflow(c0 ? 1 : 0)
        let c1 = c1a || c1b
        let (s2a, c2a) = a.v2.addingReportingOverflow(b.v2)
        let (s2, c2b) = s2a.addingReportingOverflow(c1 ? 1 : 0)
        let c2 = c2a || c2b
        let (s3a, c3a) = a.v3.addingReportingOverflow(b.v3)
        let (s3, c3b) = s3a.addingReportingOverflow(c2 ? 1 : 0)
        return (U256(v0: s0, v1: s1, v2: s2, v3: s3), c3a || c3b)
    }

    private static func rawSub(_ a: U256, _ b: U256) -> (U256, Bool) {
        let (d0, b0) = a.v0.subtractingReportingOverflow(b.v0)
        let (d1a, b1a) = a.v1.subtractingReportingOverflow(b.v1)
        let (d1, b1b) = d1a.subtractingReportingOverflow(b0 ? 1 : 0)
        let borrow1 = b1a || b1b
        let (d2a, b2a) = a.v2.subtractingReportingOverflow(b.v2)
        let (d2, b2b) = d2a.subtractingReportingOverflow(borrow1 ? 1 : 0)
        let borrow2 = b2a || b2b
        let (d3a, b3a) = a.v3.subtractingReportingOverflow(b.v3)
        let (d3, b3b) = d3a.subtractingReportingOverflow(borrow2 ? 1 : 0)
        return (U256(v0: d0, v1: d1, v2: d2, v3: d3), b3a || b3b)
    }

    private static func addMod(_ a: U256, _ b: U256) -> U256 {
        let (s, carry) = rawAdd(a, b)
        if carry || s >= U256.p { return rawSub(s, U256.p).0 }
        return s
    }

    private static func subMod(_ a: U256, _ b: U256) -> U256 {
        let (d, borrow) = rawSub(a, b)
        if borrow { return rawAdd(d, U256.p).0 }
        return d
    }

    private static func mulMod(_ a: U256, _ b: U256) -> U256 {
        var res = U256.zero
        for i in stride(from: 255, through: 0, by: -1) {
            res = addMod(res, res)
            if b.bit(i) { res = addMod(res, a) }
        }
        return res
    }

    private static func sqrMod(_ a: U256) -> U256 { mulMod(a, a) }

    private static func invMod(_ a: U256) -> U256 {
        var res = U256.one
        var base = a
        let exp = U256.pMinus2
        for i in 0..<256 {
            if exp.bit(i) { res = mulMod(res, base) }
            base = sqrMod(base)
        }
        return res
    }

    private struct JacPoint {
        var x: U256
        var y: U256
        var z: U256
        static let infinity = JacPoint(x: .one, y: .one, z: .zero)
        var isInfinity: Bool { z.isZero }
    }

    private static func doublePoint(_ pt: JacPoint) -> JacPoint {
        if pt.isInfinity || pt.y.isZero { return .infinity }
        let delta = sqrMod(pt.z)
        let gamma = sqrMod(pt.y)
        let beta = mulMod(pt.x, gamma)
        let xMinusDelta = subMod(pt.x, delta)
        let xPlusDelta = addMod(pt.x, delta)
        let t = mulMod(xMinusDelta, xPlusDelta)
        let alpha = addMod(addMod(t, t), t)

        let fourBeta = addMod(addMod(beta, beta), addMod(beta, beta))
        let eightBeta = addMod(fourBeta, fourBeta)
        let x3 = subMod(sqrMod(alpha), eightBeta)

        let yPlusZ = addMod(pt.y, pt.z)
        let z3 = subMod(subMod(sqrMod(yPlusZ), gamma), delta)

        let gamma2 = sqrMod(gamma)
        let twoG2 = addMod(gamma2, gamma2)
        let fourG2 = addMod(twoG2, twoG2)
        let eightG2 = addMod(fourG2, fourG2)
        let y3 = subMod(mulMod(alpha, subMod(fourBeta, x3)), eightG2)
        return JacPoint(x: x3, y: y3, z: z3)
    }

    private static func addAffine(_ p: JacPoint, qx: U256, qy: U256) -> JacPoint {
        if p.isInfinity { return JacPoint(x: qx, y: qy, z: .one) }
        let z1z1 = sqrMod(p.z)
        let u2 = mulMod(qx, z1z1)
        let s2 = mulMod(qy, mulMod(p.z, z1z1))
        let h = subMod(u2, p.x)
        let r = subMod(s2, p.y)
        if h.isZero {
            return r.isZero ? doublePoint(p) : .infinity
        }
        let hh = sqrMod(h)
        let hhh = mulMod(h, hh)
        let v = mulMod(p.x, hh)
        let x3 = subMod(subMod(sqrMod(r), hhh), addMod(v, v))
        let y3 = subMod(mulMod(r, subMod(v, x3)), mulMod(p.y, hhh))
        let z3 = mulMod(p.z, h)
        return JacPoint(x: x3, y: y3, z: z3)
    }

    static func publicKeyFromPrivate(_ rawPrivate: Data) -> Data {
        guard rawPrivate.count == 32 else { return Data() }
        let d = U256.fromBEData(rawPrivate)
        var acc = JacPoint.infinity
        for i in stride(from: 255, through: 0, by: -1) {
            acc = doublePoint(acc)
            if d.bit(i) {
                acc = addAffine(acc, qx: U256.gx, qy: U256.gy)
            }
        }
        let zInv = invMod(acc.z)
        let zInv2 = sqrMod(zInv)
        let zInv3 = mulMod(zInv2, zInv)
        let x = mulMod(acc.x, zInv2)
        let y = mulMod(acc.y, zInv3)
        var out = Data([0x04])
        out.append(x.toBEData())
        out.append(y.toBEData())
        return out
    }
}

/// AES-256-GCM record layer with cached `SymmetricKey` / `LegacyGCMContext`, zero-copy slicing,
/// stack nonce/AAD buffers, and direct wire-record `sealEncoded` (protocol §4).
public final class HostSecureSession {
    private let sendKey: Data
    private let recvKey: Data
    private let sendSymKey: Any?
    private let recvSymKey: Any?
    private var sendLegacyCtx: LegacyGCMContext?
    private var recvLegacyCtx: LegacyGCMContext?
    private let lock = NSLock()
    public private(set) var sendCounter: UInt64 = 0
    public private(set) var recvCounter: UInt64 = 0

    public init(sendKey: Data, recvKey: Data) {
        self.sendKey = sendKey
        self.recvKey = recvKey
        #if canImport(CryptoKit)
        if #available(iOS 13.0, *) {
            self.sendSymKey = SymmetricKey(data: sendKey)
            self.recvSymKey = SymmetricKey(data: recvKey)
        } else {
            self.sendSymKey = nil
            self.recvSymKey = nil
        }
        #else
        self.sendSymKey = nil
        self.recvSymKey = nil
        #endif
    }

    @inline(__always)
    private static func makeNonceTuple(_ ctr: UInt64) -> (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) {
        (0, 0, 0, 0,
         UInt8((ctr >> 56) & 0xff), UInt8((ctr >> 48) & 0xff), UInt8((ctr >> 40) & 0xff), UInt8((ctr >> 32) & 0xff),
         UInt8((ctr >> 24) & 0xff), UInt8((ctr >> 16) & 0xff), UInt8((ctr >> 8) & 0xff), UInt8(ctr & 0xff))
    }

    @inline(__always)
    private static func makeAADTuple(_ ctr: UInt64) -> (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) {
        (HostRecordKind.sealed.rawValue,
         UInt8((ctr >> 56) & 0xff), UInt8((ctr >> 48) & 0xff), UInt8((ctr >> 40) & 0xff), UInt8((ctr >> 32) & 0xff),
         UInt8((ctr >> 24) & 0xff), UInt8((ctr >> 16) & 0xff), UInt8((ctr >> 8) & 0xff), UInt8(ctr & 0xff))
    }

    private func getSendLegacyCtx() throws -> LegacyGCMContext {
        if let ctx = sendLegacyCtx { return ctx }
        let created = try LegacyGCMContext(key: sendKey)
        sendLegacyCtx = created
        return created
    }

    private func getRecvLegacyCtx() throws -> LegacyGCMContext {
        if let ctx = recvLegacyCtx { return ctx }
        let created = try LegacyGCMContext(key: recvKey)
        recvLegacyCtx = created
        return created
    }

    public func seal(channel: UInt8, _ payload: Data) throws -> HostRecord {
        lock.lock(); defer { lock.unlock() }
        guard sendCounter < (1 << 32) else { throw HostSessionError.exhausted }
        let ctr = sendCounter
        sendCounter += 1

        var nonceBytes = Self.makeNonceTuple(ctr)
        var aadBytes = Self.makeAADTuple(ctr)
        let plainLen = 1 + payload.count
        var body = Data(count: 8 + plainLen + 16)

        #if canImport(CryptoKit)
        if HostCrypto.useCryptoKit, #available(iOS 13.0, *), let sym = sendSymKey as? SymmetricKey {
            var plain = Data(capacity: plainLen)
            plain.append(channel)
            plain.append(payload)
            let box: AES.GCM.SealedBox = try withUnsafeBytes(of: &nonceBytes) { nRaw in
                try withUnsafeBytes(of: &aadBytes) { aRaw in
                    let n = try AES.GCM.Nonce(data: nRaw)
                    return try AES.GCM.seal(plain, using: sym, nonce: n, authenticating: aRaw)
                }
            }
            body.withUnsafeMutableBytes { outRaw in
                guard let outPtr = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var ctrBE = ctr.bigEndian
                withUnsafeBytes(of: &ctrBE) { if let b = $0.baseAddress { memcpy(outPtr, b, 8) } }
                box.ciphertext.withUnsafeBytes { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 8), b, plainLen) } }
                box.tag.withUnsafeBytes { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 8 + plainLen), b, 16) } }
            }
            return HostRecord(.sealed, body)
        }
        #endif

        let ctx = try getSendLegacyCtx()
        try withUnsafeBytes(of: &nonceBytes) { nRaw in
            try withUnsafeBytes(of: &aadBytes) { aRaw in
                try payload.withUnsafeBytes { pRaw in
                    try body.withUnsafeMutableBytes { outRaw in
                        guard let nPtr = nRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let outPtr = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            throw HostCryptoError.aesFailed
                        }
                        var ctrBE = ctr.bigEndian
                        withUnsafeBytes(of: &ctrBE) { if let b = $0.baseAddress { memcpy(outPtr, b, 8) } }
                        try ctx.sealChannelPayload(
                            noncePtr: nPtr,
                            channel: channel,
                            payloadPtr: pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            payloadCount: payload.count,
                            aadPtr: aRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            aadCount: 9,
                            outCiphertext: outPtr.advanced(by: 8),
                            outTag: outPtr.advanced(by: 8 + plainLen)
                        )
                    }
                }
            }
        }
        return HostRecord(.sealed, body)
    }

    /// Seals directly into a wire-encoded record (`u16 BE len || 0x10 || u64 BE ctr || ct || tag`) in a single allocation.
    public func sealEncoded(channel: UInt8, _ payload: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard sendCounter < (1 << 32) else { throw HostSessionError.exhausted }
        let plainLen = 1 + payload.count
        let bodyLen = 8 + plainLen + 16
        precondition(bodyLen <= 65534, "record body too large")
        let ctr = sendCounter
        sendCounter += 1

        var nonceBytes = Self.makeNonceTuple(ctr)
        var aadBytes = Self.makeAADTuple(ctr)
        let recLen = UInt16(bodyLen + 1)
        var wire = Data(count: 3 + bodyLen)

        #if canImport(CryptoKit)
        if HostCrypto.useCryptoKit, #available(iOS 13.0, *), let sym = sendSymKey as? SymmetricKey {
            var plain = Data(capacity: plainLen)
            plain.append(channel)
            plain.append(payload)
            let box: AES.GCM.SealedBox = try withUnsafeBytes(of: &nonceBytes) { nRaw in
                try withUnsafeBytes(of: &aadBytes) { aRaw in
                    let n = try AES.GCM.Nonce(data: nRaw)
                    return try AES.GCM.seal(plain, using: sym, nonce: n, authenticating: aRaw)
                }
            }
            wire.withUnsafeMutableBytes { outRaw in
                guard let outPtr = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                outPtr[0] = UInt8(recLen >> 8)
                outPtr[1] = UInt8(recLen & 0xff)
                outPtr[2] = HostRecordKind.sealed.rawValue
                var ctrBE = ctr.bigEndian
                withUnsafeBytes(of: &ctrBE) { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 3), b, 8) } }
                box.ciphertext.withUnsafeBytes { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 11), b, plainLen) } }
                box.tag.withUnsafeBytes { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 11 + plainLen), b, 16) } }
            }
            return wire
        }
        #endif

        let ctx = try getSendLegacyCtx()
        try withUnsafeBytes(of: &nonceBytes) { nRaw in
            try withUnsafeBytes(of: &aadBytes) { aRaw in
                try payload.withUnsafeBytes { pRaw in
                    try wire.withUnsafeMutableBytes { outRaw in
                        guard let nPtr = nRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let outPtr = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            throw HostCryptoError.aesFailed
                        }
                        outPtr[0] = UInt8(recLen >> 8)
                        outPtr[1] = UInt8(recLen & 0xff)
                        outPtr[2] = HostRecordKind.sealed.rawValue
                        var ctrBE = ctr.bigEndian
                        withUnsafeBytes(of: &ctrBE) { if let b = $0.baseAddress { memcpy(outPtr.advanced(by: 3), b, 8) } }
                        try ctx.sealChannelPayload(
                            noncePtr: nPtr,
                            channel: channel,
                            payloadPtr: pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            payloadCount: payload.count,
                            aadPtr: aRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            aadCount: 9,
                            outCiphertext: outPtr.advanced(by: 11),
                            outTag: outPtr.advanced(by: 11 + plainLen)
                        )
                    }
                }
            }
        }
        return wire
    }

    public func open(_ record: HostRecord) throws -> (UInt8, Data) {
        lock.lock(); defer { lock.unlock() }
        guard record.kind == HostRecordKind.sealed.rawValue else { throw HostSessionError.notSealed }
        let body = record.body
        guard body.count >= 8 + 16 + 1 else { throw HostSessionError.tooShort }
        let ctr = body.readBE64(at: 0)
        guard ctr == recvCounter else {
            throw HostSessionError.counterMismatch(expected: recvCounter, got: ctr)
        }

        let ctStart = body.startIndex + 8
        let ctEnd = body.endIndex - 16
        let ctSlice = body[ctStart..<ctEnd]
        let tagSlice = body[ctEnd..<body.endIndex]

        var nonceBytes = Self.makeNonceTuple(ctr)
        var aadBytes = Self.makeAADTuple(ctr)

        #if canImport(CryptoKit)
        if HostCrypto.useCryptoKit, #available(iOS 13.0, *), let sym = recvSymKey as? SymmetricKey {
            let plain: Data
            do {
                plain = try withUnsafeBytes(of: &nonceBytes) { nRaw in
                    try withUnsafeBytes(of: &aadBytes) { aRaw in
                        let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nRaw),
                                                        ciphertext: ctSlice, tag: tagSlice)
                        return try AES.GCM.open(box, using: sym, authenticating: aRaw)
                    }
                }
            } catch {
                throw HostSessionError.authFailed
            }
            recvCounter += 1
            return (plain[plain.startIndex], Data(plain.dropFirst()))
        }
        #endif

        let ctx: LegacyGCMContext
        do {
            ctx = try getRecvLegacyCtx()
        } catch {
            throw HostSessionError.authFailed
        }

        let ctCount = ctSlice.count
        var plain = Data(count: ctCount)
        do {
            try withUnsafeBytes(of: &nonceBytes) { nRaw in
                try withUnsafeBytes(of: &aadBytes) { aRaw in
                    try body.withUnsafeBytes { bodyRaw in
                        try plain.withUnsafeMutableBytes { pRaw in
                            guard let nPtr = nRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  let bPtr = bodyRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                throw HostCryptoError.authFailed
                            }
                            try ctx.open(
                                noncePtr: nPtr,
                                ciphertextPtr: bPtr.advanced(by: 8),
                                ciphertextCount: ctCount,
                                tagPtr: bPtr.advanced(by: 8 + ctCount),
                                aadPtr: aRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                aadCount: 9,
                                outPlaintext: pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                            )
                        }
                    }
                }
            }
        } catch {
            throw HostSessionError.authFailed
        }
        recvCounter += 1
        let ch = plain[plain.startIndex]
        return (ch, Data(plain.dropFirst()))
    }
}
