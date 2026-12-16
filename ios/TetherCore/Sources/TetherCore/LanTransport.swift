#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Lifecycle state of the opportunistic `x.tether.lan/1` encrypted TCP bulk lane (§7.11).
public enum LanState: String, Equatable, Sendable {
    case idle
    case connecting
    case active
    case failed
}

/// Directional AES-256-GCM keys derived from one `x.tether.lan/1` offer ticket and secret.
public struct LanKeys: Equatable, Sendable {
    public let c2p: Data
    public let p2c: Data
    public init(c2p: Data, p2c: Data) { self.c2p = c2p; self.p2c = p2c }
}

/// One-time encrypted-BLE offer advertising an ephemeral host LAN bulk-sync listener.
public struct LanOffer: Codable, Equatable, Sendable {
    public let addrs: [String]
    public let port: Int
    public let ticketId: String
    public let secret: String
    public let ttlMs: Int

    public init(addrs: [String], port: Int, ticketId: String, secret: String, ttlMs: Int = LanProtocol.defaultTtlMs) {
        self.addrs = addrs
        self.port = port
        self.ticketId = ticketId
        self.secret = secret
        self.ttlMs = ttlMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.addrs = try c.decode([String].self, forKey: .addrs)
        self.port = try c.decode(Int.self, forKey: .port)
        self.ticketId = try c.decode(String.self, forKey: .ticketId)
        self.secret = try c.decode(String.self, forKey: .secret)
        self.ttlMs = try c.decodeIfPresent(Int.self, forKey: .ttlMs) ?? LanProtocol.defaultTtlMs
    }

    public func validated(allowLoopback: Bool = false) -> (offer: LanOffer, secretData: Data)? {
        guard !addrs.isEmpty, addrs.count <= LanProtocol.maxAddrs else { return nil }
        var seen = Set<String>()
        var kept: [String] = []
        for ip in addrs where LanProtocol.isAllowedAddress(ip, allowLoopback: allowLoopback) && seen.insert(ip).inserted {
            kept.append(ip)
        }
        guard !kept.isEmpty else { return nil }
        guard (1...65_535).contains(port) else { return nil }
        let trimmed = ticketId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ticketId.count <= LanProtocol.maxTicketLen else { return nil }
        guard let secretData = Data(base64URL: secret), secretData.count == LanProtocol.secretBytes else { return nil }
        guard (LanProtocol.minTtlMs...LanProtocol.maxTtlMs).contains(ttlMs) else { return nil }
        return (LanOffer(addrs: kept, port: port, ticketId: ticketId, secret: secret, ttlMs: ttlMs), secretData)
    }
}

/// Shared wire constants, crypto derivation, address filtering, and message allowlists for `x.tether.lan/1`.
public enum LanProtocol {
    public static let hkdfInfo = Data("tether/lan/1 keys".utf8)
    public static let secretBytes = 32
    public static let ticketBytes = 16
    public static let maxTicketLen = 64
    public static let maxAddrs = 8
    public static let minTtlMs = 1_000
    public static let maxTtlMs = 60_000
    public static let defaultTtlMs = 15_000
    public static let connectTimeoutMs = 1_500
    public static let handshakeTimeoutMs = 2_000
    public static let idleTimeoutMs = 30_000
    public static let maxControlBytes = 65_000
    public static let maxAcceptAttempts = 8

    private static let bulkSyncTypes: Set<String> = [
        MsgType.smsBatch, MsgType.callsBatch, MsgType.contactsBatch,
        MsgType.syncIds, MsgType.lists, MsgType.smsScheduled, MsgType.smsUnread,
    ]
    private static let deniedPrefixes = [
        "rmnet", "ccmni", "pdp", "wwan", "tun", "tap", "ppp", "lo",
        "clat", "v4-rmnet", "dummy", "ipsec", "seth_lte", "sit", "gre", "epdg",
    ]
    private static let allowedPrefixes = [
        "swlan", "softap", "ap", "wlan", "bt-pan", "rndis", "ncm", "usb", "en", "eth", "p2p",
    ]

    public static func deriveKeys(ticketId: String, secret: Data) -> LanKeys {
        precondition(secret.count == secretBytes, "secret must be 32 bytes")
        let okm = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data(ticketId.utf8),
            info: hkdfInfo,
            outputByteCount: 64
        )
        let bytes = okm.withUnsafeBytes { Data($0) }
        return LanKeys(c2p: Data(bytes.prefix(32)), p2c: Data(bytes.suffix(32)))
    }

    public static func clientProof(ticketId: String, secret: Data) -> Data {
        hmac(key: secret, msg: Data("C2P:\(ticketId)".utf8))
    }

    public static func hostProof(ticketId: String, secret: Data) -> Data {
        hmac(key: secret, msg: Data("P2C:\(ticketId)".utf8))
    }

    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[a.startIndex + i] ^ b[b.startIndex + i]
        }
        return diff == 0
    }

    public static func isAllowedInboundType(_ type: String) -> Bool {
        bulkSyncTypes.contains(type) && !type.hasPrefix("call.") && !type.hasPrefix("audio.") &&
            type != MsgType.unpair && !type.hasPrefix(Ext.lan)
    }

    public static func isAllowedInterface(_ iface: String) -> Bool {
        let name = iface.lowercased()
        guard !name.isEmpty else { return false }
        if deniedPrefixes.contains(where: { name.hasPrefix($0) }) { return false }
        return allowedPrefixes.contains(where: { name.hasPrefix($0) })
    }

    /// Strict dotted IPv4 check permitting RFC 1918, IPv4 link-local, and (only when `allowLoopback`) `127.0.0.1`.
    public static func isAllowedAddress(_ ip: String, allowLoopback: Bool = false) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var o: [Int] = []
        o.reserveCapacity(4)
        for p in parts {
            guard !p.isEmpty, p.count <= 3, !(p.count > 1 && p.first == "0") else { return false }
            guard p.allSatisfy({ $0 >= "0" && $0 <= "9" }), let v = Int(p), (0...255).contains(v) else { return false }
            o.append(v)
        }
        let (a, b, c, d) = (o[0], o[1], o[2], o[3])
        if allowLoopback && a == 127 && b == 0 && c == 0 && d == 1 { return true }
        if a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 169 && b == 254 && !(c == 0 && d == 0) && !(c == 255 && d == 255) { return true }
        return false
    }

    public static func randomBytes(_ count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        var out = Data(count: count)
        for i in 0..<count { out[i] = UInt8.random(in: 0...255, using: &rng) }
        return out
    }

    private static func hmac(key: Data, msg: Data) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key))
        return Data(code)
    }

    fileprivate static func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}

// MARK: - Portable POSIX TCP helpers (Darwin + Linux Glibc/Musl)

enum LanSocket {
    private static let streamType: Int32 = {
        #if canImport(Glibc)
        Int32(SOCK_STREAM.rawValue)
        #else
        SOCK_STREAM
        #endif
    }()

    private static let sendFlags: Int32 = {
        #if canImport(Glibc) || canImport(Musl)
        Int32(MSG_NOSIGNAL)
        #else
        0
        #endif
    }()

    static func closeFd(_ fd: Int32) {
        guard fd >= 0 else { return }
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #elseif canImport(Glibc)
        _ = Glibc.close(fd)
        #elseif canImport(Musl)
        _ = Musl.close(fd)
        #endif
    }

    static func shutdownFd(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = shutdown(fd, Int32(SHUT_RDWR))
    }

    private static func configure(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    private static func makeAddr(_ host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = host.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        return ok == 1 ? addr : nil
    }

    /// Races up to `addrs.count` non-blocking IPv4 TCP connects in one `poll` loop within `timeoutMs`.
    static func connectFirst(addrs: [String], port: Int, timeoutMs: Int) -> Int32? {
        guard (1...65_535).contains(port), !addrs.isEmpty else { return nil }
        var pending: [Int32] = []
        pending.reserveCapacity(addrs.count)
        defer { for fd in pending { closeFd(fd) } }

        for ip in addrs {
            guard var addr = makeAddr(ip, port: UInt16(port)) else { continue }
            let fd = socket(AF_INET, streamType, 0)
            guard fd >= 0 else { continue }
            configure(fd)
            setNonBlocking(fd)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 {
                return fd
            }
            if errno == EINPROGRESS {
                pending.append(fd)
            } else {
                closeFd(fd)
            }
        }

        let deadline = LanProtocol.nowMs() + Int64(max(1, timeoutMs))
        while !pending.isEmpty {
            let left = Int32(max(0, min(Int64(Int32.max), deadline - LanProtocol.nowMs())))
            if left <= 0 { break }
            var pfds = pending.map { pollfd(fd: $0, events: Int16(POLLOUT), revents: 0) }
            let pr = pfds.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), left) }
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            if pr == 0 { break }
            var next: [Int32] = []
            for (idx, pfd) in pfds.enumerated() {
                if pfd.revents == 0 {
                    next.append(pfd.fd)
                    continue
                }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(pfd.fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0 {
                    let winner = pfd.fd
                    for other in next { closeFd(other) }
                    for other in pfds[(idx + 1)...] { closeFd(other.fd) }
                    pending.removeAll()
                    return winner
                }
                closeFd(pfd.fd)
            }
            pending = next
        }
        return nil
    }

    static func listen(host: String = "127.0.0.1", port: Int = 0) -> (fd: Int32, port: Int)? {
        guard var addr = makeAddr(host, port: UInt16(port)) else { return nil }
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setNonBlocking(fd)
        let brc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard brc == 0, Foundation_listen(fd, 8) == 0 else { closeFd(fd); return nil }
        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let grc = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &blen)
            }
        }
        guard grc == 0 else { closeFd(fd); return nil }
        return (fd, Int(UInt16(bigEndian: bound.sin_port)))
    }

    private static func Foundation_listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.listen(fd, backlog)
        #elseif canImport(Glibc)
        Glibc.listen(fd, backlog)
        #elseif canImport(Musl)
        Musl.listen(fd, backlog)
        #else
        -1
        #endif
    }

    static func acceptClient(listenFd: Int32, timeoutMs: Int) -> Int32? {
        var pfd = pollfd(fd: listenFd, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, Int32(max(1, timeoutMs)))
        guard pr > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return nil }
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let cfd = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                accept(listenFd, $0, &len)
            }
        }
        guard cfd >= 0 else { return nil }
        configure(cfd)
        setNonBlocking(cfd)
        return cfd
    }

    static func writeAll(fd: Int32, data: Data, timeoutMs: Int) -> Bool {
        if data.isEmpty { return true }
        let deadline = LanProtocol.nowMs() + Int64(max(1, timeoutMs))
        var offset = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while offset < data.count {
                let n = send(fd, base.advanced(by: offset), data.count - offset, sendFlags)
                if n > 0 {
                    offset += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    let left = Int32(max(0, min(Int64(Int32.max), deadline - LanProtocol.nowMs())))
                    if left <= 0 { return false }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pr = poll(&pfd, 1, left)
                    if pr <= 0 {
                        if pr < 0 && errno == EINTR { continue }
                        return false
                    }
                    continue
                }
                return false
            }
            return true
        }
    }

    /// Returns `> 0` bytes read, `0` on poll timeout, `-1` on EOF or error.
    static func readSome(fd: Int32, buffer: UnsafeMutablePointer<UInt8>, capacity: Int, timeoutMs: Int) -> Int {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, Int32(max(1, timeoutMs)))
        if pr < 0 { return errno == EINTR ? 0 : -1 }
        if pr == 0 { return 0 }
        let n = recv(fd, buffer, capacity, 0)
        if n > 0 { return n }
        if n == 0 { return -1 }
        return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? 0 : -1
    }

    static func readOneRecord(fd: Int32, reader: inout RecordReader, deadlineMs: Int64, maxBody: Int) -> Record? {
        var tmp = [UInt8](repeating: 0, count: 4096)
        while true {
            do {
                if let rec = try reader.next() { return rec }
            } catch {
                return nil
            }
            if reader.pendingBytes > maxBody + 3 { return nil }
            let left = Int(deadlineMs - LanProtocol.nowMs())
            if left <= 0 { return nil }
            let n = tmp.withUnsafeMutableBufferPointer { readSome(fd: fd, buffer: $0.baseAddress!, capacity: $0.count, timeoutMs: left) }
            if n < 0 { return nil }
            if n > 0 { reader.append(Data(tmp.prefix(n))) }
        }
    }
}

/// Ephemeral host-side `x.tether.lan/1` TCP server used for cross-platform tests, benchmarks, and loopback verification.
public final class LanHostServer: @unchecked Sendable {
    public let offer: LanOffer
    private let secret: Data
    private var listenFd: Int32
    private let handshakeTimeoutMs: Int
    private let idleTimeoutMs: Int
    private let lock = NSLock()
    private var clientFd: Int32 = -1
    private var crypto: SecureSession?
    private var inLoop = false
    private var closed = false
    private var lastBulkAtMs: Int64 = 0
    private let ready = DispatchSemaphore(value: 0)
    private var readySignaled = false
    public var onClosed: (() -> Void)?

    public init?(
        host: String = "127.0.0.1",
        addrs: [String]? = nil,
        ttlMs: Int = LanProtocol.defaultTtlMs,
        handshakeTimeoutMs: Int = LanProtocol.handshakeTimeoutMs,
        idleTimeoutMs: Int = LanProtocol.idleTimeoutMs
    ) {
        guard let bound = LanSocket.listen(host: host, port: 0) else { return nil }
        self.listenFd = bound.fd
        self.handshakeTimeoutMs = handshakeTimeoutMs
        self.idleTimeoutMs = idleTimeoutMs
        let ticketId = LanProtocol.randomBytes(LanProtocol.ticketBytes).base64URL()
        let secret = LanProtocol.randomBytes(LanProtocol.secretBytes)
        self.secret = secret
        self.offer = LanOffer(addrs: addrs ?? [host], port: bound.port, ticketId: ticketId, secret: secret.base64URL(), ttlMs: ttlMs)
        let deadline = LanProtocol.nowMs() + Int64(ttlMs)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runLoop(deadlineMs: deadline)
        }
    }

    deinit { close() }

    public var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return !closed && clientFd >= 0 && crypto != nil
    }

    @discardableResult
    public func waitUntilReady(timeoutMs: Int = LanProtocol.connectTimeoutMs) -> Bool {
        _ = ready.wait(timeout: .now() + .milliseconds(timeoutMs))
        return isActive
    }

    /// Seals and sends one `0x00` bulk control payload, closing and returning `false` on any error.
    public func trySendBulk(_ payload: Data) -> Bool {
        guard payload.count <= LanProtocol.maxControlBytes else { return false }
        lock.lock()
        guard !closed, clientFd >= 0, let session = crypto else { lock.unlock(); return false }
        let fd = clientFd
        let wire: Data
        do {
            wire = try session.seal(channel: Proto.channelControl, payload).encoded()
        } catch {
            lock.unlock(); close(); return false
        }
        let ok = LanSocket.writeAll(fd: fd, data: wire, timeoutMs: 2_000)
        if ok { lastBulkAtMs = LanProtocol.nowMs() }
        lock.unlock()
        if !ok { close() }
        return ok
    }

    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        let lfd = listenFd
        let cfd = clientFd
        let deferClose = inLoop
        if !deferClose {
            listenFd = -1
            clientFd = -1
        }
        crypto = nil
        let shouldSignal = !readySignaled
        readySignaled = true
        let cb = onClosed
        lock.unlock()
        if shouldSignal { ready.signal() }
        if !wasClosed {
            if deferClose {
                LanSocket.shutdownFd(lfd)
                LanSocket.shutdownFd(cfd)
            } else {
                LanSocket.closeFd(lfd)
                LanSocket.closeFd(cfd)
            }
            cb?()
        }
    }

    private func runLoop(deadlineMs: Int64) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        inLoop = true
        lock.unlock()
        defer {
            lock.lock()
            let wasClosed = closed
            closed = true
            inLoop = false
            let lfd = listenFd
            let cfd = clientFd
            listenFd = -1
            clientFd = -1
            crypto = nil
            let shouldSignal = !readySignaled
            readySignaled = true
            let cb = onClosed
            lock.unlock()
            if shouldSignal { ready.signal() }
            LanSocket.closeFd(lfd)
            LanSocket.closeFd(cfd)
            if !wasClosed { cb?() }
        }
        let keys = LanProtocol.deriveKeys(ticketId: offer.ticketId, secret: secret)
        let expectedClient = LanProtocol.clientProof(ticketId: offer.ticketId, secret: secret)
        let hostProof = LanProtocol.hostProof(ticketId: offer.ticketId, secret: secret)
        var attempts = 0
        var acceptedFd: Int32 = -1
        while attempts < LanProtocol.maxAcceptAttempts {
            lock.lock(); let stop = closed; let lfd = listenFd; lock.unlock()
            if stop || lfd < 0 || LanProtocol.nowMs() >= deadlineMs { break }
            let pollMs = min(100, max(10, Int(deadlineMs - LanProtocol.nowMs())))
            guard let cfd = LanSocket.acceptClient(listenFd: lfd, timeoutMs: pollMs) else { continue }
            attempts += 1
            if verify(cfd: cfd, keys: keys, expectedClient: expectedClient, hostProof: hostProof) {
                acceptedFd = cfd
                break
            }
            LanSocket.closeFd(cfd)
        }
        guard acceptedFd >= 0 else { return }
        var drain = [UInt8](repeating: 0, count: 128)
        let step = min(500, max(25, idleTimeoutMs / 4))
        while true {
            lock.lock()
            let stop = closed
            let idle = LanProtocol.nowMs() - lastBulkAtMs
            lock.unlock()
            if stop || idle >= Int64(idleTimeoutMs) { break }
            let n = drain.withUnsafeMutableBufferPointer { LanSocket.readSome(fd: acceptedFd, buffer: $0.baseAddress!, capacity: $0.count, timeoutMs: step) }
            if n != 0 { break }
        }
    }

    private func verify(cfd: Int32, keys: LanKeys, expectedClient: Data, hostProof: Data) -> Bool {
        let session = SecureSession(sendKey: keys.p2c, recvKey: keys.c2p)
        var reader = RecordReader()
        guard let rec = LanSocket.readOneRecord(fd: cfd, reader: &reader, deadlineMs: LanProtocol.nowMs() + Int64(handshakeTimeoutMs), maxBody: 256),
              let (ch, payload) = try? session.open(rec),
              ch == Proto.channelFinish,
              LanProtocol.constantTimeEquals(payload, expectedClient),
              let reply = try? session.seal(channel: Proto.channelFinish, hostProof).encoded(),
              LanSocket.writeAll(fd: cfd, data: reply, timeoutMs: handshakeTimeoutMs)
        else { return false }
        lock.lock()
        guard !closed else { lock.unlock(); return false }
        clientFd = cfd
        crypto = session
        lastBulkAtMs = LanProtocol.nowMs()
        let lfd = listenFd
        listenFd = -1
        let shouldSignal = !readySignaled
        readySignaled = true
        lock.unlock()
        LanSocket.closeFd(lfd)
        if shouldSignal { ready.signal() }
        return true
    }
}

/// Client-side `x.tether.lan/1` extension (§7.11), compatible with Apple platforms and Linux.
public final class LanClientExtension: TetherExtension, @unchecked Sendable {
    public let id = Ext.lan
    public let types: Set<String> = [Ext.lan]

    public var onMessage: ((MessageHeader, Data) -> Void)?
    public var onStateChanged: ((LanState, Int) -> Void)?
    public var allowLoopback: Bool = false
    public var connectTimeoutMs: Int = LanProtocol.connectTimeoutMs
    public var handshakeTimeoutMs: Int = LanProtocol.handshakeTimeoutMs
    public var idleTimeoutMs: Int = LanProtocol.idleTimeoutMs

    private let lock = NSLock()
    private var host: ExtensionHost?
    private var generation: UInt64 = 0
    private var activeFd: Int32 = -1
    private var _state: LanState = .idle

    public var state: LanState {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    public init() {}
    deinit { close() }

    public func start(_ host: ExtensionHost) {
        lock.lock(); self.host = host; lock.unlock()
    }

    public func stop() {
        lock.lock(); self.host = nil; lock.unlock()
        close()
    }

    public func linkChanged(_ session: ExtensionSession, up: Bool) {
        if !up { close() }
    }

    @discardableResult
    public func request(_ session: ExtensionSession) -> Int? {
        session.request(Ext.lan, Empty())
    }

    public func received(_ message: ExtensionMessage, on session: ExtensionSession) throws {
        guard message.t == Ext.lan, !session.inCall else { return }
        guard let raw = try? message.body(LanOffer.self) else {
            lock.lock(); let h = host; lock.unlock()
            h?.log("lan offer ignored: malformed")
            return
        }
        connect(offer: raw)
    }

    public func connect(offer rawOffer: LanOffer) {
        guard let (offer, secret) = rawOffer.validated(allowLoopback: allowLoopback) else { return }
        let candidates = Array(offer.addrs.prefix(4))
        lock.lock()
        generation &+= 1
        let gen = generation
        let prev = activeFd
        activeFd = -1
        let cto = connectTimeoutMs
        let hto = handshakeTimeoutMs
        let ito = idleTimeoutMs
        lock.unlock()
        LanSocket.shutdownFd(prev)
        updateState(gen: gen, next: .connecting, bytes: 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runClient(gen: gen, offer: offer, addrs: candidates, secret: secret, connectTimeoutMs: cto, handshakeTimeoutMs: hto, idleTimeoutMs: ito)
        }
    }

    public func close() {
        lock.lock()
        generation &+= 1
        let prev = activeFd
        activeFd = -1
        let changed = _state != .idle
        _state = .idle
        let cb = onStateChanged
        lock.unlock()
        LanSocket.shutdownFd(prev)
        if changed { cb?(.idle, 0) }
    }

    private func isCurrent(_ gen: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == gen
    }

    private func updateState(gen: UInt64, next: LanState, bytes: Int) {
        lock.lock()
        guard generation == gen else { lock.unlock(); return }
        if _state == next && bytes == 0 { lock.unlock(); return }
        _state = next
        let cb = onStateChanged
        lock.unlock()
        cb?(next, bytes)
    }

    private func runClient(
        gen: UInt64,
        offer: LanOffer,
        addrs: [String],
        secret: Data,
        connectTimeoutMs: Int,
        handshakeTimeoutMs: Int,
        idleTimeoutMs: Int
    ) {
        var bytesReceived = 0
        guard let fd = LanSocket.connectFirst(addrs: addrs, port: offer.port, timeoutMs: connectTimeoutMs) else {
            updateState(gen: gen, next: .idle, bytes: 0)
            return
        }
        lock.lock()
        if generation != gen {
            lock.unlock()
            LanSocket.closeFd(fd)
            return
        }
        activeFd = fd
        lock.unlock()
        defer {
            lock.lock()
            if activeFd == fd { activeFd = -1 }
            lock.unlock()
            LanSocket.closeFd(fd)
            updateState(gen: gen, next: .idle, bytes: bytesReceived)
        }

        let keys = LanProtocol.deriveKeys(ticketId: offer.ticketId, secret: secret)
        let session = SecureSession(sendKey: keys.c2p, recvKey: keys.p2c)
        let clientProof = LanProtocol.clientProof(ticketId: offer.ticketId, secret: secret)
        let expectedHost = LanProtocol.hostProof(ticketId: offer.ticketId, secret: secret)
        guard let helloWire = try? session.seal(channel: Proto.channelFinish, clientProof).encoded(),
              LanSocket.writeAll(fd: fd, data: helloWire, timeoutMs: handshakeTimeoutMs)
        else { return }

        var reader = RecordReader()
        guard let reply = LanSocket.readOneRecord(fd: fd, reader: &reader, deadlineMs: LanProtocol.nowMs() + Int64(handshakeTimeoutMs), maxBody: 256),
              let (rch, rpayload) = try? session.open(reply),
              rch == Proto.channelFinish,
              LanProtocol.constantTimeEquals(rpayload, expectedHost)
        else { return }

        updateState(gen: gen, next: .active, bytes: 0)
        var lastAt = LanProtocol.nowMs()
        let step = min(500, max(25, idleTimeoutMs / 4))
        var buf = [UInt8](repeating: 0, count: 65_536)

        while isCurrent(gen) {
            do {
                while let rec = try reader.next() {
                    let (ch, payload) = try session.open(rec)
                    guard ch == Proto.channelControl, payload.count <= LanProtocol.maxControlBytes else { return }
                    let header = try Control.header(payload)
                    guard LanProtocol.isAllowedInboundType(header.t) else { return }
                    bytesReceived += rec.body.count + 3
                    lastAt = LanProtocol.nowMs()
                    lock.lock(); let cb = onMessage; lock.unlock()
                    cb?(header, payload)
                }
            } catch {
                return
            }
            if reader.pendingBytes > LanProtocol.maxControlBytes + 64 { return }
            if LanProtocol.nowMs() - lastAt >= Int64(idleTimeoutMs) { return }
            let n = buf.withUnsafeMutableBufferPointer { LanSocket.readSome(fd: fd, buffer: $0.baseAddress!, capacity: $0.count, timeoutMs: step) }
            if n < 0 { return }
            if n > 0 { reader.append(Data(buf.prefix(n))) }
        }
    }
}
