import Foundation
import XCTest
@testable import TetherCore

final class LanTransportTests: XCTestCase {
    private final class Port: ExtensionPort {
        var transport = "l2cap", inCall = false
        var sent: [Data] = []
        func send(_ type: String, _ body: any Encodable, expectReply: Bool, re: Int?) -> Int? {
            let encoded = try! Control.encode(type, body, id: expectReply ? 900 + sent.count : nil, re: re)
            sent.append(encoded)
            return expectReply ? (900 + sent.count - 1) : 0
        }
    }

    private func env(_ t: String, _ body: Data, id: Int? = nil, re: Int? = nil) -> Data {
        var obj: [String: Any] = [
            "t": t,
            "b": (try? JSONSerialization.jsonObject(with: body)) ?? [String: Any](),
        ]
        if let id { obj["id"] = id }
        if let re { obj["re"] = re }
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    private func closedLocalPort() -> Int {
        let bound = LanSocket.listen(host: "127.0.0.1", port: 0)!
        LanSocket.closeFd(bound.fd)
        return bound.port
    }

    func testFixtureCryptoVectorsAndOfferValidation() throws {
        let raw = try Data(contentsOf: ContractFixtures.repo.appendingPathComponent("protocol/fixtures/x.tether.lan.json"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let crypto = try XCTUnwrap(obj["crypto"] as? [String: String])
        let ticketId = try XCTUnwrap(crypto["ticketId"])
        let secret = try XCTUnwrap(Data(base64URL: try XCTUnwrap(crypto["secret"])))
        let keys = LanProtocol.deriveKeys(ticketId: ticketId, secret: secret)
        XCTAssertEqual(keys.c2p.hex, crypto["k_c2p"])
        XCTAssertEqual(keys.p2c.hex, crypto["k_p2c"])
        XCTAssertEqual(LanProtocol.clientProof(ticketId: ticketId, secret: secret).hex, crypto["c_proof"])
        XCTAssertEqual(LanProtocol.hostProof(ticketId: ticketId, secret: secret).hex, crypto["p_proof"])
        XCTAssertTrue(LanProtocol.constantTimeEquals(keys.c2p, keys.c2p))
        XCTAssertFalse(LanProtocol.constantTimeEquals(keys.c2p, keys.p2c))
        XCTAssertFalse(LanProtocol.constantTimeEquals(Data([1]), Data([1, 2])))

        let ext = try XCTUnwrap(try ContractFixtures.extensions()[Ext.lan])
        let offer = try JSONDecoder().decode(LanOffer.self, from: try XCTUnwrap(ext.variants["offer"]))
        let validated = try XCTUnwrap(offer.validated())
        XCTAssertEqual(validated.offer.addrs, ["192.168.43.1", "10.0.0.12"])
        XCTAssertEqual(validated.offer.port, 49152)
        XCTAssertEqual(validated.offer.ttlMs, 15000)

        let ll = try JSONDecoder().decode(LanOffer.self, from: try XCTUnwrap(ext.variants["offer_link_local"]))
        XCTAssertNotNil(ll.validated())
        let unknown = try JSONDecoder().decode(LanOffer.self, from: try XCTUnwrap(ext.variants["unknown"]))
        XCTAssertEqual(unknown.addrs, ["172.16.0.1"])

        // Default ttlMs when omitted
        let noTtlJson = Data(#"{"addrs":["192.168.1.2"],"port":5000,"ticketId":"t1","secret":"\#(offer.secret)"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(LanOffer.self, from: noTtlJson).ttlMs, LanProtocol.defaultTtlMs)

        // Invalid offers
        XCTAssertNil(LanOffer(addrs: [], port: 5000, ticketId: "t", secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: (1...9).map { "10.0.0.\($0)" }, port: 5000, ticketId: "t", secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: ["8.8.8.8", "100.64.0.1", "127.0.0.1"], port: 5000, ticketId: "t", secret: offer.secret).validated())
        XCTAssertNotNil(LanOffer(addrs: ["127.0.0.1"], port: 5000, ticketId: "t", secret: offer.secret).validated(allowLoopback: true))
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 0, ticketId: "t", secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 70000, ticketId: "t", secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: "  ", secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: String(repeating: "a", count: 65), secret: offer.secret).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: "t", secret: "%%%").validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: "t", secret: Data(repeating: 1, count: 16).base64URL()).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: "t", secret: offer.secret, ttlMs: 500).validated())
        XCTAssertNil(LanOffer(addrs: ["192.168.1.2"], port: 5000, ticketId: "t", secret: offer.secret, ttlMs: 90_000).validated())
    }

    func testAddressInterfaceAndInboundAllowlists() {
        for ip in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.0.1", "169.254.1.2"] {
            XCTAssertTrue(LanProtocol.isAllowedAddress(ip), ip)
        }
        for ip in ["127.0.0.1", "8.8.8.8", "100.64.0.1", "172.15.0.1", "172.32.0.1", "169.254.0.0", "169.254.255.255", "010.0.0.1", "10.0.0", "10.0.0.256", "10.a.0.1", "::1"] {
            XCTAssertFalse(LanProtocol.isAllowedAddress(ip), ip)
        }
        XCTAssertTrue(LanProtocol.isAllowedAddress("127.0.0.1", allowLoopback: true))
        XCTAssertFalse(LanProtocol.isAllowedAddress("127.0.0.2", allowLoopback: true))

        for iface in ["wlan0", "swlan0", "softap0", "ap0", "en0", "eth0", "bt-pan", "rndis0", "ncm0", "usb0", "p2p0"] {
            XCTAssertTrue(LanProtocol.isAllowedInterface(iface), iface)
        }
        for iface in ["", "rmnet_data0", "ccmni0", "pdp0", "tun0", "tap0", "ppp0", "lo", "clat4", "v4-rmnet0", "ipsec0", "wwan0", "dummy0", "seth_lte0", "sit0", "gre0", "epdg0", "other0"] {
            XCTAssertFalse(LanProtocol.isAllowedInterface(iface), iface)
        }

        for t in [MsgType.smsBatch, MsgType.callsBatch, MsgType.contactsBatch, MsgType.syncIds, MsgType.lists, MsgType.smsScheduled, MsgType.smsUnread] {
            XCTAssertTrue(LanProtocol.isAllowedInboundType(t), t)
        }
        for t in [MsgType.callState, MsgType.callDial, MsgType.audioStart, MsgType.unpair, MsgType.status, Ext.lan, Ext.telemetry] {
            XCTAssertFalse(LanProtocol.isAllowedInboundType(t), t)
        }
    }

    func testLoopbackHandshakeAndFiveThousandMessageBurst() throws {
        let server = try XCTUnwrap(LanHostServer(host: "127.0.0.1", ttlMs: 5_000, idleTimeoutMs: 5_000))
        defer { server.close() }
        let client = LanClientExtension()
        client.allowLoopback = true
        client.idleTimeoutMs = 5_000

        let total = 5_000
        let lock = NSLock()
        var count = 0
        var ordered = true
        var lastBytes = 0
        let allReceived = expectation(description: "all 5000 messages")
        let becameIdle = expectation(description: "client idle after close")
        var activeSeen = false

        client.onMessage = { header, payload in
            let idx = (try? JSONSerialization.jsonObject(with: payload) as? [String: Any])?["b"] as? [String: Any]
            let i = idx?["i"] as? Int ?? -1
            lock.lock()
            if header.t != MsgType.smsBatch || i != count { ordered = false }
            count += 1
            let done = count == total
            lock.unlock()
            if done { allReceived.fulfill() }
        }
        client.onStateChanged = { state, bytes in
            lock.lock()
            if state == .active { activeSeen = true }
            let fire = activeSeen && state == .idle
            if state == .idle { lastBytes = bytes }
            lock.unlock()
            if fire { becameIdle.fulfill() }
        }

        let reg = ExtensionRegistry()
        let port = Port()
        try reg.register(client)
        reg.start()
        reg.linkUp(port)
        reg.peerCaps(["\(Ext.lan)/1"])

        // Malformed offer ignored safely
        let badEnv = env(Ext.lan, Data(#"{"bad":1}"#.utf8))
        XCTAssertTrue(reg.route(try Control.header(badEnv), badEnv))
        XCTAssertEqual(client.state, .idle)

        // Valid offer starts LAN lane
        let offerEnv = env(Ext.lan, try JSONEncoder().encode(server.offer))
        XCTAssertTrue(reg.route(try Control.header(offerEnv), offerEnv))
        XCTAssertTrue(server.waitUntilReady(timeoutMs: 2_000))
        XCTAssertTrue(server.isActive)

        // Oversized payload rejected without closing
        XCTAssertFalse(server.trySendBulk(Data(count: LanProtocol.maxControlBytes + 1)))

        // Listener port is closed immediately after verification
        XCTAssertNil(LanSocket.connectFirst(addrs: ["127.0.0.1"], port: server.offer.port, timeoutMs: 200))

        for i in 0..<total {
            let payload = Data(#"{"t":"sms.batch","b":{"i":\#(i),"more":\#(i + 1 < total)}}"#.utf8)
            XCTAssertTrue(server.trySendBulk(payload), "send \(i)")
        }
        wait(for: [allReceived], timeout: 15)
        XCTAssertTrue(ordered)

        server.close()
        wait(for: [becameIdle], timeout: 3)
        XCTAssertGreaterThan(lastBytes, 0)
        XCTAssertFalse(server.isActive)
        reg.linkDown()
        reg.stop()
    }

    func testRogueClientsRejectedWithoutBurningTicket() throws {
        let server = try XCTUnwrap(LanHostServer(host: "127.0.0.1", ttlMs: 5_000, handshakeTimeoutMs: 500, idleTimeoutMs: 5_000))
        defer { server.close() }
        let secret = try XCTUnwrap(Data(base64URL: server.offer.secret))
        let keys = LanProtocol.deriveKeys(ticketId: server.offer.ticketId, secret: secret)
        let p = server.offer.port

        func sendRogue(_ data: Data) {
            let fd = LanSocket.connectFirst(addrs: ["127.0.0.1"], port: p, timeoutMs: 1_000)!
            defer { LanSocket.closeFd(fd) }
            _ = LanSocket.writeAll(fd: fd, data: data, timeoutMs: 500)
            var buf = [UInt8](repeating: 0, count: 16)
            let n = buf.withUnsafeMutableBufferPointer { LanSocket.readSome(fd: fd, buffer: $0.baseAddress!, capacity: 16, timeoutMs: 1_000) }
            XCTAssertEqual(n, -1)
        }

        // Wrong ticket proof
        let s1 = SecureSession(sendKey: keys.c2p, recvKey: keys.p2c)
        sendRogue(try s1.seal(channel: Proto.channelFinish, LanProtocol.clientProof(ticketId: "wrong", secret: secret)).encoded())

        // Tampered ciphertext
        let s2 = SecureSession(sendKey: keys.c2p, recvKey: keys.p2c)
        var wire = try s2.seal(channel: Proto.channelFinish, LanProtocol.clientProof(ticketId: server.offer.ticketId, secret: secret)).encoded()
        wire[wire.count - 1] ^= 0xFF
        sendRogue(wire)

        // Zero-length record (FramingError.zeroLength must abort immediately)
        sendRogue(Data([0x00, 0x00]))

        // Real client still succeeds
        let got = expectation(description: "real client received")
        let client = LanClientExtension()
        client.allowLoopback = true
        client.onMessage = { _, _ in got.fulfill() }
        client.connect(offer: server.offer)
        XCTAssertTrue(server.waitUntilReady(timeoutMs: 2_000))
        XCTAssertTrue(server.trySendBulk(Data(#"{"t":"sms.batch","b":{"more":false}}"#.utf8)))
        wait(for: [got], timeout: 2)
        client.close()
    }

    func testClientRejectsBadHostProofReplayAndDisallowedTypes() throws {
        let secret = Data(1...32)
        let ticket = "t-sec"
        let keys = LanProtocol.deriveKeys(ticketId: ticket, secret: secret)

        func runRogueHost(_ body: @escaping (Int32, SecureSession) throws -> Void) -> Int {
            let bound = LanSocket.listen(host: "127.0.0.1", port: 0)!
            defer { LanSocket.closeFd(bound.fd) }
            let offer = LanOffer(addrs: ["127.0.0.1"], port: bound.port, ticketId: ticket, secret: secret.base64URL())
            let client = LanClientExtension()
            client.allowLoopback = true
            client.handshakeTimeoutMs = 500
            client.idleTimeoutMs = 2_000
            let lock = NSLock()
            var delivered = 0
            let idle = expectation(description: "idle")
            var fired = false
            client.onMessage = { _, _ in lock.lock(); delivered += 1; lock.unlock() }
            client.onStateChanged = { s, _ in
                if s == .idle {
                    lock.lock(); let ok = !fired; fired = true; lock.unlock()
                    if ok { idle.fulfill() }
                }
            }
            client.connect(offer: offer)
            let cfd = LanSocket.acceptClient(listenFd: bound.fd, timeoutMs: 2_000)!
            defer { LanSocket.closeFd(cfd) }
            let ss = SecureSession(sendKey: keys.p2c, recvKey: keys.c2p)
            var reader = RecordReader()
            _ = LanSocket.readOneRecord(fd: cfd, reader: &reader, deadlineMs: Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) + 1_000, maxBody: 256)
            try? body(cfd, ss)
            wait(for: [idle], timeout: 3)
            client.close()
            return delivered
        }

        XCTAssertEqual(runRogueHost { fd, ss in
            _ = LanSocket.writeAll(fd: fd, data: try ss.seal(channel: Proto.channelFinish, Data(count: 32)).encoded(), timeoutMs: 500)
        }, 0)

        XCTAssertEqual(runRogueHost { fd, ss in
            _ = LanSocket.writeAll(fd: fd, data: try ss.seal(channel: Proto.channelFinish, LanProtocol.hostProof(ticketId: ticket, secret: secret)).encoded(), timeoutMs: 500)
            _ = LanSocket.writeAll(fd: fd, data: try ss.seal(channel: Proto.channelControl, Data(#"{"t":"call.state","b":{}}"#.utf8)).encoded(), timeoutMs: 500)
        }, 0)

        XCTAssertEqual(runRogueHost { fd, ss in
            _ = LanSocket.writeAll(fd: fd, data: try ss.seal(channel: Proto.channelFinish, LanProtocol.hostProof(ticketId: ticket, secret: secret)).encoded(), timeoutMs: 500)
            let first = try ss.seal(channel: Proto.channelControl, Data(#"{"t":"sms.batch","b":{"more":false}}"#.utf8)).encoded()
            _ = LanSocket.writeAll(fd: fd, data: first + first, timeoutMs: 500)
        }, 1)
    }

    func testInCallSuppressionTimeoutRaceFallbackAndIdleAutoClose() throws {
        let server = try XCTUnwrap(LanHostServer(host: "127.0.0.1", ttlMs: 5_000, idleTimeoutMs: 150))
        let hostClosed = expectation(description: "host idle auto-close")
        server.onClosed = { hostClosed.fulfill() }

        let client = LanClientExtension()
        client.allowLoopback = true
        client.connectTimeoutMs = 200
        client.idleTimeoutMs = 150
        let reg = ExtensionRegistry()
        let port = Port()
        port.inCall = true
        try reg.register(client)
        reg.start()
        reg.linkUp(port)
        reg.peerCaps(["\(Ext.lan)/1"])

        // Suppressed during active call
        let offerEnv = env(Ext.lan, try JSONEncoder().encode(server.offer))
        XCTAssertTrue(reg.route(try Control.header(offerEnv), offerEnv))
        XCTAssertEqual(client.state, .idle)

        // Multi-IP race: slow RFC1918 + fast 127.0.0.1 -> connects cleanly and then idle auto-closes
        let clientIdle = expectation(description: "client idle auto-close")
        let lock = NSLock()
        var sawActive = false
        var idleFired = false
        client.onStateChanged = { s, _ in
            lock.lock()
            if s == .active { sawActive = true }
            let fire = sawActive && s == .idle && !idleFired
            if fire { idleFired = true }
            lock.unlock()
            if fire { clientIdle.fulfill() }
        }
        let raced = LanOffer(addrs: ["10.255.255.1", "127.0.0.1"], port: server.offer.port, ticketId: server.offer.ticketId, secret: server.offer.secret, ttlMs: 5_000)
        client.connect(offer: raced)
        XCTAssertTrue(server.waitUntilReady(timeoutMs: 1_500))
        wait(for: [hostClosed, clientIdle], timeout: 3)

        // Closed port -> immediate fallback to idle
        let failIdle = expectation(description: "closed port fallback")
        client.onStateChanged = { s, _ in if s == .idle { failIdle.fulfill() } }
        client.connect(offer: LanOffer(addrs: ["127.0.0.1"], port: closedLocalPort(), ticketId: "t", secret: server.offer.secret))
        wait(for: [failIdle], timeout: 2)

        // Mid-stream client close -> host trySendBulk reports false for BLE fallback
        let s2 = try XCTUnwrap(LanHostServer(host: "127.0.0.1", ttlMs: 5_000, idleTimeoutMs: 5_000))
        let c2 = LanClientExtension()
        c2.allowLoopback = true
        c2.connect(offer: s2.offer)
        XCTAssertTrue(s2.waitUntilReady(timeoutMs: 1_500))
        c2.close()
        let big = Data(repeating: 0x41, count: 16_384)
        var failed = false
        for _ in 0..<128 {
            if !s2.trySendBulk(big) { failed = true; break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(failed)
        XCTAssertFalse(s2.isActive)
        s2.close()
        reg.stop()
    }
}
