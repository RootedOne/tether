import Foundation
import Darwin

/// Pinned crypto primitives for `x.tether.lan/1`.
public enum HostLanCrypto {
    public static let hkdfInfo = Data("tether/lan/1 keys".utf8)

    public static func deriveKeys(secret: Data, ticketId: String) -> (c2p: Data, p2c: Data) {
        let okm = HostCrypto.hkdfSHA256(ikm: secret, salt: Data(ticketId.utf8), info: hkdfInfo, length: 64)
        return (Data(okm.prefix(32)), Data(okm.suffix(32)))
    }

    public static func clientProof(secret: Data, ticketId: String) -> Data {
        HostCrypto.hmacSHA256(key: secret, data: Data(("C2P:" + ticketId).utf8))
    }

    public static func peripheralProof(secret: Data, ticketId: String) -> Data {
        HostCrypto.hmacSHA256(key: secret, data: Data(("P2C:" + ticketId).utf8))
    }
}

/// Interface and IPv4 allow/deny filtering for `x.tether.lan/1`.
public enum HostLanFilter {
    private static let deniedPrefixes = ["pdp_ip", "utun", "lo", "ipsec", "awdl", "llw"]
    private static let allowedPrefixes = ["en", "bridge", "ap"]

    public static func isAllowedInterface(_ name: String, allowLoopback: Bool = false) -> Bool {
        if allowLoopback && name.hasPrefix("lo") { return true }
        for bad in deniedPrefixes {
            if name.hasPrefix(bad) { return false }
        }
        for good in allowedPrefixes {
            if name.hasPrefix(good) { return true }
        }
        return false
    }

    public static func isAllowedIPv4(_ ip: String, allowLoopback: Bool = false) -> Bool {
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        let a = parts[0], b = parts[1]
        // Loopback 127.0.0.0/8
        if a == 127 { return allowLoopback }
        // CGNAT 100.64.0.0/10 explicitly rejected
        if a == 100 && (b >= 64 && b <= 127) { return false }
        // RFC1918: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if a == 10 { return true }
        if a == 172 && (b >= 16 && b <= 31) { return true }
        if a == 192 && b == 168 { return true }
        // Link-local: 169.254.0.0/16
        if a == 169 && b == 254 { return true }
        return false
    }

    public static func discoverCandidateAddresses(allowLoopback: Bool = false) -> [String] {
        var found: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let p = cur {
                let flags = Int32(p.pointee.ifa_flags)
                let up = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                if up,
                   let nameC = p.pointee.ifa_name,
                   let addr = p.pointee.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_INET) {
                    let name = String(cString: nameC)
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                   &hostBuf, socklen_t(hostBuf.count),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostBuf)
                        if isAllowedInterface(name, allowLoopback: allowLoopback) &&
                           isAllowedIPv4(ip, allowLoopback: allowLoopback) &&
                           !found.contains(ip) {
                            found.append(ip)
                        }
                    }
                }
                cur = p.pointee.ifa_next
            }
        }
        return found
    }
}

/// Ephemeral RFC1918/link-local TCP bulk transfer server for `x.tether.lan/1` (POSIX sockets, iOS 12–27).
public final class HostLanServer {
    public struct Config {
        public var handshakeTimeoutMs: Int = 2000
        public var idleTimeoutSeconds: TimeInterval = 30.0
        public var ticketTTLMs: Int = 15_000
        public var allowLoopbackForTesting: Bool = false

        public init(handshakeTimeoutMs: Int = 2000,
                    idleTimeoutSeconds: TimeInterval = 30.0,
                    ticketTTLMs: Int = 15_000,
                    allowLoopbackForTesting: Bool = false) {
            self.handshakeTimeoutMs = handshakeTimeoutMs
            self.idleTimeoutSeconds = idleTimeoutSeconds
            self.ticketTTLMs = ticketTTLMs
            self.allowLoopbackForTesting = allowLoopbackForTesting
        }
    }

    public var config: Config
    public var onClientVerified: (() -> Void)?
    public var onReceiveControl: ((Data) -> Void)?
    public var onClosed: (() -> Void)?

    private let stateLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "app.tether.host.lan.accept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "app.tether.host.lan.io", qos: .userInitiated)
    private let timerQueue = DispatchQueue(label: "app.tether.host.lan.timer", qos: .userInitiated)

    private var listenFd: Int32 = -1
    private var clientFd: Int32 = -1
    private var activeSession: HostSecureSession?
    private var activeTicketId: String?
    private var activeSecret: Data?
    private var ticketExpiresAt: Date = .distantPast
    private var ticketWorkItem: DispatchWorkItem?
    private var idleWorkItem: DispatchWorkItem?
    private var idleGeneration: UInt64 = 0
    private var lastActivityTime: CFAbsoluteTime = 0

    public private(set) var listeningPort: Int = 0

    public init(config: Config = Config()) {
        self.config = config
    }

    deinit {
        stopAll()
    }

    public var isClientConnected: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return clientFd >= 0 && activeSession != nil
    }

    public var isListening: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return listenFd >= 0
    }

    /// Opens an ephemeral TCP listener and returns a `HostLanOffer` (or nil if no eligible LAN address exists).
    public func openOffer() -> HostLanOffer? {
        let addrs: [String]
        if config.allowLoopbackForTesting {
            addrs = ["127.0.0.1"]
        } else {
            addrs = HostLanFilter.discoverCandidateAddresses(allowLoopback: false)
        }
        guard !addrs.isEmpty else { return nil }

        stopAll()

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = 0
        sin.sin_addr.s_addr = config.allowLoopbackForTesting ? inet_addr("127.0.0.1") : INADDR_ANY

        let bindOk = withUnsafePointer(to: &sin) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOk == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            return nil
        }

        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOk = withUnsafeMutablePointer(to: &bound) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &boundLen)
            }
        }
        guard nameOk == 0 else {
            Darwin.close(fd)
            return nil
        }

        let port = Int(UInt16(bigEndian: bound.sin_port))
        let ticketId = "lan-" + hostRandomBytes(8).hex
        let secret = hostRandomBytes(32)
        let ttlMs = config.ticketTTLMs

        stateLock.lock()
        self.listenFd = fd
        self.listeningPort = port
        self.activeTicketId = ticketId
        self.activeSecret = secret
        self.ticketExpiresAt = Date().addingTimeInterval(TimeInterval(ttlMs) / 1000.0)
        let expiryItem = DispatchWorkItem { [weak self] in
            self?.expireListenerIfUnclaimed(ticketId: ticketId)
        }
        self.ticketWorkItem = expiryItem
        stateLock.unlock()

        timerQueue.asyncAfter(deadline: .now() + .milliseconds(ttlMs), execute: expiryItem)
        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFd: fd, ticketId: ticketId, secret: secret)
        }

        return HostLanOffer(addrs: addrs, port: port, ticketId: ticketId, secret: secret.base64URL(), ttlMs: ttlMs)
    }

    private func expireListenerIfUnclaimed(ticketId: String) {
        stateLock.lock()
        let shouldClose = (activeTicketId == ticketId && listenFd >= 0)
        let fd = shouldClose ? listenFd : -1
        if shouldClose {
            listenFd = -1
            listeningPort = 0
            activeTicketId = nil
            activeSecret = nil
        }
        stateLock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func acceptLoop(listenFd: Int32, ticketId: String, secret: Data) {
        while true {
            var peerAddr = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let connFd = withUnsafeMutablePointer(to: &peerAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFd, sa, &peerLen)
                }
            }
            if connFd < 0 { break }

            var yes: Int32 = 1
            setsockopt(connFd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(connFd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var sockBuf: Int32 = 262_144
            setsockopt(connFd, SOL_SOCKET, SO_SNDBUF, &sockBuf, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(connFd, SOL_SOCKET, SO_RCVBUF, &sockBuf, socklen_t(MemoryLayout<Int32>.size))

            // Check ticket still active
            stateLock.lock()
            let stillValid = (self.listenFd == listenFd && self.activeTicketId == ticketId && Date() < self.ticketExpiresAt)
            stateLock.unlock()
            if !stillValid {
                Darwin.close(connFd)
                break
            }

            // Perform handshake synchronously on a worker so rogue connections NEVER burn the ticket
            let verifiedSession = performServerHandshake(fd: connFd, ticketId: ticketId, secret: secret)
            if let session = verifiedSession {
                // Valid client verified: IMMEDIATELY close listening socket & burn ticket
                stateLock.lock()
                let oldListen = self.listenFd
                self.listenFd = -1
                self.listeningPort = 0
                self.activeTicketId = nil
                self.activeSecret = nil
                self.ticketWorkItem?.cancel()
                self.ticketWorkItem = nil
                self.clientFd = connFd
                self.activeSession = session
                stateLock.unlock()

                if oldListen >= 0 {
                    Darwin.shutdown(oldListen, SHUT_RDWR)
                    Darwin.close(oldListen)
                }

                // Clear handshake timeout on established socket (use idle timer instead)
                Self.setSocketTimeout(fd: connFd, ms: 0)
                startIdleTimer(for: connFd)
                onClientVerified?()

                ioQueue.async { [weak self] in
                    guard let self = self else {
                        Darwin.shutdown(connFd, SHUT_RDWR)
                        Darwin.close(connFd)
                        return
                    }
                    self.clientReadLoop(fd: connFd, session: session)
                }
                break
            } else {
                // Rogue / wrong-ticket / tampered / zero-length connection: close ONLY this socket, keep listening!
                Darwin.shutdown(connFd, SHUT_RDWR)
                Darwin.close(connFd)
            }
        }
    }

    private func performServerHandshake(fd: Int32, ticketId: String, secret: Data) -> HostSecureSession? {
        Self.setSocketTimeout(fd: fd, ms: config.handshakeTimeoutMs)
        let keys = HostLanCrypto.deriveKeys(secret: secret, ticketId: ticketId)
        let expectedClientProof = HostLanCrypto.clientProof(secret: secret, ticketId: ticketId)
        let serverProof = HostLanCrypto.peripheralProof(secret: secret, ticketId: ticketId)

        let session = HostSecureSession(sendKey: keys.p2c, recvKey: keys.c2p)
        var reader = HostRecordReader()
        var buf = [UInt8](repeating: 0, count: 4096)

        // Read until we get the first complete record (or timeout / error)
        var firstRecord: HostRecord?
        while firstRecord == nil {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { return nil }
            buf.withUnsafeBufferPointer { bPtr in
                reader.append(bytes: UnsafeBufferPointer(start: bPtr.baseAddress, count: n))
            }
            do {
                if let rec = try reader.next() {
                    firstRecord = rec
                }
            } catch {
                // Zero-length or malformed framing
                return nil
            }
            if reader.pendingBytes > 65540 { return nil }
        }

        guard let rec = firstRecord else { return nil }
        guard let (ch, payload) = try? session.open(rec),
              ch == HostProto.channelFinish,
              HostCrypto.constantTimeEqual(payload, expectedClientProof) else {
            return nil
        }

        guard let reply = try? session.seal(channel: HostProto.channelFinish, serverProof) else {
            return nil
        }
        guard Self.writeAll(fd: fd, data: reply.encoded()) else {
            return nil
        }
        return session
    }

    private func clientReadLoop(fd: Int32, session: HostSecureSession) {
        defer { Darwin.close(fd) }
        var reader = HostRecordReader()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            touchActivity()
            buf.withUnsafeBufferPointer { bPtr in
                reader.append(bytes: UnsafeBufferPointer(start: bPtr.baseAddress, count: n))
            }
            do {
                let records = try reader.drain()
                for rec in records {
                    let (ch, payload) = try session.open(rec)
                    if ch == HostProto.channelControl {
                        onReceiveControl?(payload)
                    }
                }
            } catch {
                break
            }
        }
        closeClient(expectedFd: fd)
    }

    /// Sends one control payload over the active LAN TCP stream. Returns `false` immediately on close/RST so caller falls back to BLE.
    public func trySendBulk(_ controlJSON: Data) -> Bool {
        stateLock.lock()
        let fd = clientFd
        let session = activeSession
        stateLock.unlock()

        guard fd >= 0, let session = session else { return false }
        guard let encoded = try? session.sealEncoded(channel: HostProto.channelControl, controlJSON) else { return false }
        guard Self.writeAll(fd: fd, data: encoded) else {
            closeClient(expectedFd: fd)
            return false
        }
        touchActivity()
        return true
    }

    @inline(__always)
    private func touchActivity() {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        lastActivityTime = now
        stateLock.unlock()
    }

    private func startIdleTimer(for fd: Int32) {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        idleWorkItem?.cancel()
        idleGeneration &+= 1
        let gen = idleGeneration
        lastActivityTime = now
        stateLock.unlock()
        scheduleIdleCheck(fd: fd, gen: gen, delay: config.idleTimeoutSeconds)
    }

    private func scheduleIdleCheck(fd: Int32, gen: UInt64, delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            self.stateLock.lock()
            guard self.clientFd == fd && self.idleGeneration == gen else {
                self.stateLock.unlock()
                return
            }
            let remaining = self.config.idleTimeoutSeconds - (now - self.lastActivityTime)
            self.stateLock.unlock()

            if remaining > 0.005 {
                self.scheduleIdleCheck(fd: fd, gen: gen, delay: remaining)
            } else {
                self.closeClient(expectedFd: fd)
            }
        }
        stateLock.lock()
        guard clientFd == fd && idleGeneration == gen else {
            stateLock.unlock()
            return
        }
        idleWorkItem = item
        stateLock.unlock()
        timerQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func closeClient(expectedFd: Int32? = nil) {
        stateLock.lock()
        if let exp = expectedFd, clientFd != exp {
            stateLock.unlock()
            return
        }
        let fd = clientFd
        clientFd = -1
        activeSession = nil
        idleGeneration &+= 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
        stateLock.unlock()

        if fd >= 0 {
            // Unblock clientReadLoop's Darwin.recv; clientReadLoop is the sole owner that calls Darwin.close(fd).
            Darwin.shutdown(fd, SHUT_RDWR)
            onClosed?()
        }
    }

    public func stopAll() {
        stateLock.lock()
        let lfd = listenFd
        let cfd = clientFd
        listenFd = -1
        clientFd = -1
        listeningPort = 0
        activeSession = nil
        activeTicketId = nil
        activeSecret = nil
        ticketWorkItem?.cancel()
        ticketWorkItem = nil
        idleGeneration &+= 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
        stateLock.unlock()

        if lfd >= 0 {
            Darwin.shutdown(lfd, SHUT_RDWR)
            Darwin.close(lfd)
        }
        if cfd >= 0 {
            Darwin.shutdown(cfd, SHUT_RDWR)
            onClosed?()
        }
    }

    public static func setSocketTimeout(fd: Int32, ms: Int) {
        var tv = timeval(tv_sec: ms / 1000, tv_usec: Int32((ms % 1000) * 1000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    public static func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            let total = data.count
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }
}
