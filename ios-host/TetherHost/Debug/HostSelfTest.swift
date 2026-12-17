#if DEBUG
import CoreBluetooth
import Darwin
import Foundation
import UIKit

/// 13 deterministic on-device self-test suites invoked via `--selftest` launch argument.
public enum HostSelfTest {
    private struct Failure: Error {
        let detail: String
    }

    private static func expect(_ cond: Bool, _ msg: String) throws {
        if !cond { throw Failure(detail: msg) }
    }

    private static func loadFixture(_ filename: String) throws -> Data {
        if let url = Bundle.main.url(forResource: (filename as NSString).deletingPathExtension,
                                     withExtension: (filename as NSString).pathExtension,
                                     subdirectory: "Fixtures"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        if let resPath = Bundle.main.resourcePath {
            let p = (resPath as NSString).appendingPathComponent("Fixtures/\(filename)")
            if let data = try? Data(contentsOf: URL(fileURLWithPath: p)) {
                return data
            }
        }
        throw Failure(detail: "Missing fixture Fixtures/\(filename)")
    }

    public static func runAllAndExit() {
        let suites: [(String, () throws -> Void)] = [
            ("1_vectors_cryptokit", suite1VectorsCryptoKit),
            ("2_vectors_legacy_and_interop", suite2VectorsLegacyAndInterop),
            ("3_pairing_code_and_qr", suite3PairingCodeAndQR),
            ("4_g711_ulaw", suite4G711),
            ("5_telemetry_fixtures", suite5Telemetry),
            ("6_lan_vectors_and_filter", suite6LanVectorsAndFilter),
            ("7_lan_tcp_loopback", suite7LanLoopback),
            ("8_opus_roundtrip_plc", suite8OpusRoundTrip),
            ("9_sim_enumerator", suite9SimEnumerator),
            ("10_schedule_store_ingest", suite10ScheduleStoreIngest),
            ("11_ble_service_and_queue", suite11BleServiceAndQueue),
            ("12_hub_protocol_smoke", suite12HubSmoke),
            ("13_uikit_ltr_rtl_layout", suite13UIKitLayout),
            ("14_clipboard_ingest_formats_and_dedup", suite14ClipboardIngestAndDedup),
            ("15_outbound_tethersend_envelope_and_resume", suite15OutboundTetherSendAndResume),
            ("16_ios15_shortcuts_wizard_en_fa_render", suite16iOS15ShortcutsWizardRender)
        ]

        var passed = 0
        var firstFailure: String?
        for (name, fn) in suites {
            HostCrypto.forceLegacyCrypto = false
            do {
                try fn()
                passed += 1
                let line = "[SELFTEST] OK \(name)"
                print(line)
                NSLog("%@", line)
            } catch let f as Failure {
                let line = "[SELFTEST] FAIL \(name): \(f.detail)"
                print(line)
                NSLog("%@", line)
                if firstFailure == nil { firstFailure = "\(name): \(f.detail)" }
            } catch {
                let line = "[SELFTEST] FAIL \(name): \(error)"
                print(line)
                NSLog("%@", line)
                if firstFailure == nil { firstFailure = "\(name): \(error)" }
            }
            fflush(stdout)
        }
        HostCrypto.forceLegacyCrypto = false

        if let fail = firstFailure {
            let summary = "[SELFTEST] FAIL \(fail) (\(passed)/\(suites.count))"
            print(summary)
            NSLog("%@", summary)
            fflush(stdout)
            fflush(stderr)
            usleep(100_000)
            exit(1)
        } else {
            let summary = "[SELFTEST] PASS \(passed)/\(suites.count)"
            print(summary)
            NSLog("%@", summary)
            fflush(stdout)
            fflush(stderr)
            usleep(100_000)
            exit(0)
        }
    }

    // MARK: - Suite 1 & 2: vectors.json Handshakes (CryptoKit + LegacyCrypto + Interop + Tamper/Replay)

    private struct VectorsFile: Decodable {
        struct G711Vec: Decodable {
            let pcm: [Int16]
            let ulaw: String
            let decoded: [Int16]
        }
        struct HandshakeVec: Decodable {
            let mode: String
            let s_C_priv: String
            let S_C: String
            let e_C_priv: String
            let E_C: String
            let n_C: String
            let s_P_priv: String
            let S_P: String
            let e_P_priv: String
            let E_P: String
            let n_P: String
            let token: String
            let hello_record: String
            let hello_ack_record: String
            let dh1: String
            let dh2: String
            let dh3: String
            let th: String
            let k_c2p: String
            let k_p2c: String
            let fin_c2p_record: String
            let fin_p2c_record: String
            let c2p_ctr1_plain: String
            let c2p_ctr1_record: String
            let p2c_ctr1_plain: String
            let p2c_ctr1_record: String
        }
        struct PairingVec: Decodable {
            let S_P: String
            let token: String
            let name: String
            let string: String
            let link: String
        }
        let g711: G711Vec
        let handshakes: [HandshakeVec]
        let pairing_code: PairingVec
    }

    private static func verifyAllHandshakes(forceLegacy: Bool) throws {
        HostCrypto.forceLegacyCrypto = forceLegacy
        defer { HostCrypto.forceLegacyCrypto = false }

        let data = try loadFixture("vectors.json")
        let vecs = try JSONDecoder().decode(VectorsFile.self, from: data)
        try expect(vecs.handshakes.count >= 2, "expected pair + resume handshakes")

        for hv in vecs.handshakes {
            let sC = try HostPrivateKey(rawRepresentation: Data(hex: hv.s_C_priv)!)
            let eC = try HostPrivateKey(rawRepresentation: Data(hex: hv.e_C_priv)!)
            let sP = try HostPrivateKey(rawRepresentation: Data(hex: hv.s_P_priv)!)
            let eP = try HostPrivateKey(rawRepresentation: Data(hex: hv.e_P_priv)!)
            try expect(sC.publicKeyX963.hex == hv.S_C, "\(hv.mode) S_C mismatch")
            try expect(eC.publicKeyX963.hex == hv.E_C, "\(hv.mode) E_C mismatch")
            try expect(sP.publicKeyX963.hex == hv.S_P, "\(hv.mode) S_P mismatch")
            try expect(eP.publicKeyX963.hex == hv.E_P, "\(hv.mode) E_P mismatch")

            let nC = Data(hex: hv.n_C)!
            let nP = Data(hex: hv.n_P)!
            let token: Data? = hv.token.isEmpty ? nil : Data(hex: hv.token)!

            let central = HostCentralHandshake(staticKey: sC, peerStatic: sP.publicKeyX963, token: token, ephemeral: eC, nonce: nC)
            let peripheral = HostPeripheralHandshake(staticKey: sP, ephemeral: eP, nonce: nP)

            let helloRec = central.hello()
            try expect(helloRec.encoded().hex == hv.hello_record, "\(hv.mode) hello_record mismatch")

            let ackRec = try peripheral.receiveHello(helloRec, paired: hv.mode == "resume" ? sC.publicKeyX963 : nil, token: token)
            try expect(ackRec.encoded().hex == hv.hello_ack_record, "\(hv.mode) hello_ack_record mismatch")

            let (cSession, finC2P) = try central.receive(ackRec)
            try expect(finC2P.encoded().hex == hv.fin_c2p_record, "\(hv.mode) fin_c2p_record mismatch")
            try expect(central.keys?.transcriptHash.hex == hv.th, "\(hv.mode) th mismatch")
            try expect(central.keys?.c2p.hex == hv.k_c2p, "\(hv.mode) k_c2p mismatch")
            try expect(central.keys?.p2c.hex == hv.k_p2c, "\(hv.mode) k_p2c mismatch")

            let (pSession, finP2C) = try peripheral.receiveFinish(finC2P)
            try expect(finP2C.encoded().hex == hv.fin_p2c_record, "\(hv.mode) fin_p2c_record mismatch")
            try expect(peripheral.keys == central.keys, "\(hv.mode) peripheral keys mismatch")

            try HostCentralHandshake.verifyFinish(cSession, keys: central.keys!, record: finP2C)

            // Verify counter 1 records in both directions
            let c2pPlain = Data(hex: hv.c2p_ctr1_plain)!
            let c2pRec = try cSession.seal(channel: c2pPlain[0], Data(c2pPlain.dropFirst()))
            try expect(c2pRec.encoded().hex == hv.c2p_ctr1_record, "\(hv.mode) c2p_ctr1_record mismatch")
            let (ch1, pl1) = try pSession.open(c2pRec)
            try expect(ch1 == c2pPlain[0] && pl1 == Data(c2pPlain.dropFirst()), "\(hv.mode) c2p_ctr1 open mismatch")

            let p2cPlain = Data(hex: hv.p2c_ctr1_plain)!
            let p2cRec = try pSession.seal(channel: p2cPlain[0], Data(p2cPlain.dropFirst()))
            try expect(p2cRec.encoded().hex == hv.p2c_ctr1_record, "\(hv.mode) p2c_ctr1_record mismatch")
            let (ch2, pl2) = try cSession.open(p2cRec)
            try expect(ch2 == p2cPlain[0] && pl2 == Data(p2cPlain.dropFirst()), "\(hv.mode) p2c_ctr1 open mismatch")
        }
    }

    private static func suite1VectorsCryptoKit() throws {
        if #available(iOS 13.0, *) {
            try verifyAllHandshakes(forceLegacy: false)
        } else {
            // On iOS 12, CryptoKit is absent by design; verify LegacyCrypto handles default path seamlessly.
            try verifyAllHandshakes(forceLegacy: false)
        }
    }

    private static func suite2VectorsLegacyAndInterop() throws {
        try verifyAllHandshakes(forceLegacy: true)

        // Cross-interop (CryptoKit <-> LegacyCrypto) + tamper & replay rejection
        let keyA = hostRandomBytes(32)
        let keyB = hostRandomBytes(32)
        let sender = HostSecureSession(sendKey: keyA, recvKey: keyB)
        let receiver = HostSecureSession(sendKey: keyB, recvKey: keyA)

        // Seal on CryptoKit (if iOS 13+), open on LegacyCrypto
        HostCrypto.forceLegacyCrypto = false
        let msg = Data("cross-interop-payload-تست-123".utf8)
        let rec0 = try sender.seal(channel: HostProto.channelControl, msg)

        HostCrypto.forceLegacyCrypto = true
        let (ch0, pl0) = try receiver.open(rec0)
        try expect(ch0 == HostProto.channelControl && pl0 == msg, "CK->Legacy interop failed")

        // Seal on LegacyCrypto, open on CryptoKit (if iOS 13+)
        let rec1 = try sender.seal(channel: HostProto.channelControl, msg)
        HostCrypto.forceLegacyCrypto = false
        let (ch1, pl1) = try receiver.open(rec1)
        try expect(ch1 == HostProto.channelControl && pl1 == msg, "Legacy->CK interop failed")

        // Replay rejection (counter 0 replayed when expecting 2)
        HostCrypto.forceLegacyCrypto = true
        do {
            _ = try receiver.open(rec0)
            throw Failure(detail: "replay should have failed")
        } catch let err as HostSessionError {
            try expect(err == .counterMismatch(expected: 2, got: 0), "unexpected replay error \(err)")
        }

        // Tamper rejection (flip 1 bit in ciphertext/tag)
        let rec2 = try sender.seal(channel: HostProto.channelControl, msg)
        var tampered = rec2
        tampered.body[tampered.body.count - 1] ^= 0x01
        do {
            _ = try receiver.open(tampered)
            throw Failure(detail: "tamper should have failed")
        } catch let err as HostSessionError {
            try expect(err == .authFailed, "expected authFailed on tamper, got \(err)")
        }
        HostCrypto.forceLegacyCrypto = false
    }

    // MARK: - Suite 3: Pairing Code & CIQRCodeGenerator

    private static func suite3PairingCodeAndQR() throws {
        let data = try loadFixture("vectors.json")
        let vecs = try JSONDecoder().decode(VectorsFile.self, from: data)
        let pv = vecs.pairing_code

        let code = HostPairingCode(peripheralKey: Data(hex: pv.S_P)!, token: Data(hex: pv.token)!, deviceName: pv.name)
        try expect(code.string == pv.string, "pairing string mismatch")
        try expect(code.link == pv.link, "pairing link mismatch")
        try expect(HostPairingCode.parse(pv.string) == code, "parse string roundtrip failed")
        try expect(HostPairingCode.parse(pv.link) == code, "parse link roundtrip failed")

        let img = HostTheme.makeQRCode(code.link, dimension: 200)
        try expect(img != nil && img!.size.width > 0, "CIQRCodeGenerator returned nil/empty image")
    }

    // MARK: - Suite 4: G.711 u-law

    private static func suite4G711() throws {
        let data = try loadFixture("vectors.json")
        let vecs = try JSONDecoder().decode(VectorsFile.self, from: data)
        let encoded = HostG711.encode(vecs.g711.pcm)
        try expect(encoded.hex == vecs.g711.ulaw, "G.711 encode mismatch")
        let decoded = HostG711.decode(encoded)
        try expect(decoded == vecs.g711.decoded, "G.711 decode mismatch")
    }

    // MARK: - Suite 5: Telemetry Fixtures + Canonical Parity + Rules + Throttle

    private static func suite5Telemetry() throws {
        let fullData = try loadFixture("x.tether.telemetry.json")
        let deltaData = try loadFixture("x.tether.telemetry.delta.json")

        let fullObj = try JSONSerialization.jsonObject(with: fullData) as! [String: Any]
        let fullVariants = fullObj["variants"] as! [String: Any]
        for key in ["full", "reboot", "eco", "minimal"] {
            let vData = try JSONSerialization.data(withJSONObject: fullVariants[key]!, options: [.sortedKeys])
            let decoded = try JSONDecoder().decode(HostTelemetryDelta.self, from: vData)
            let reencoded = try decoded.canonicalData()
            let vStr = String(data: vData, encoding: .utf8)!.replacingOccurrences(of: "\\/", with: "/")
            let rStr = String(data: reencoded, encoding: .utf8)!
            try expect(rStr == vStr, "telemetry.\(key) canonical mismatch")
        }

        let deltaObj = try JSONSerialization.jsonObject(with: deltaData) as! [String: Any]
        let deltaVariants = deltaObj["variants"] as! [String: Any]
        for key in ["delta", "urgent", "minimal"] {
            let vData = try JSONSerialization.data(withJSONObject: deltaVariants[key]!, options: [.sortedKeys])
            let decoded = try JSONDecoder().decode(HostTelemetryDelta.self, from: vData)
            let reencoded = try decoded.canonicalData()
            let vStr = String(data: vData, encoding: .utf8)!.replacingOccurrences(of: "\\/", with: "/")
            let rStr = String(data: reencoded, encoding: .utf8)!
            try expect(rStr == vStr, "telemetry.delta.\(key) canonical mismatch")
        }

        // "none" -> "out" and sg = 0 when sv != "in"
        let simOut = HostSimTelemetry(sl: 0, sg: 4, cr: "Irancell", nt: "LTE", sv: "none")
        try expect(simOut.sv == "out", "expected none -> out, got \(String(describing: simOut.sv))")
        try expect(simOut.sg == 0, "expected sg=0 when out of service, got \(simOut.sg)")

        // 5 s throttle + urgent bypass
        let eng = HostTelemetryEngine(minIntervalSeconds: 5.0)
        let t0 = Date(timeIntervalSince1970: 1_763_800_000)
        let s1 = HostTelemetryState(sims: [HostSimTelemetry(sl: 0, sg: 4, cr: "MCI", nt: "5G", sv: "in")], bat: 80, chg: false)
        let e1 = eng.evaluate(state: s1, now: t0, urgent: false)
        try expect(e1?.type == HostMsgType.extTelemetry && e1?.delta.seq == 1, "first emit should be full snapshot seq 1")

        let s2 = HostTelemetryState(sims: s1.sims, bat: 79, chg: false)
        try expect(eng.evaluate(state: s2, now: t0.addingTimeInterval(2.0), urgent: false) == nil, "should throttle within 5 s")

        let eUrg = eng.evaluate(state: s2, now: t0.addingTimeInterval(2.5), urgent: true)
        try expect(eUrg?.type == HostMsgType.extTelemetryDelta && eUrg?.delta.urg == true && eUrg?.delta.bat == 79, "urgent should bypass 5 s throttle")

        // Identical state after 10 s should be suppressed
        try expect(eng.evaluate(state: s2, now: t0.addingTimeInterval(10.0), urgent: false) == nil, "unchanged state must be suppressed")
    }

    // MARK: - Suite 6: x.tether.lan.json Crypto Vectors & Interface/IP Filtering

    private static func suite6LanVectorsAndFilter() throws {
        struct LanFixture: Decodable {
            struct CryptoVec: Decodable {
                let ticketId: String
                let secret: String
                let k_c2p: String
                let k_p2c: String
                let c_proof: String
                let p_proof: String
            }
            let crypto: CryptoVec
        }

        let data = try loadFixture("x.tether.lan.json")
        let fix = try JSONDecoder().decode(LanFixture.self, from: data)
        guard let secret = Data(base64URL: fix.crypto.secret) else {
            throw Failure(detail: "bad base64url secret")
        }

        for forceLegacy in [false, true] {
            HostCrypto.forceLegacyCrypto = forceLegacy
            let (c2p, p2c) = HostLanCrypto.deriveKeys(secret: secret, ticketId: fix.crypto.ticketId)
            let cp = HostLanCrypto.clientProof(secret: secret, ticketId: fix.crypto.ticketId)
            let pp = HostLanCrypto.peripheralProof(secret: secret, ticketId: fix.crypto.ticketId)
            try expect(c2p.hex == fix.crypto.k_c2p, "lan k_c2p mismatch (legacy=\(forceLegacy))")
            try expect(p2c.hex == fix.crypto.k_p2c, "lan k_p2c mismatch (legacy=\(forceLegacy))")
            try expect(cp.hex == fix.crypto.c_proof, "lan c_proof mismatch (legacy=\(forceLegacy))")
            try expect(pp.hex == fix.crypto.p_proof, "lan p_proof mismatch (legacy=\(forceLegacy))")
        }
        HostCrypto.forceLegacyCrypto = false

        // Interface allow/deny
        try expect(HostLanFilter.isAllowedInterface("en0"), "en0 must be allowed")
        try expect(HostLanFilter.isAllowedInterface("bridge100"), "bridge100 must be allowed")
        try expect(HostLanFilter.isAllowedInterface("ap1"), "ap1 must be allowed")
        try expect(!HostLanFilter.isAllowedInterface("pdp_ip0"), "pdp_ip0 must be denied")
        try expect(!HostLanFilter.isAllowedInterface("utun0"), "utun0 must be denied")
        try expect(!HostLanFilter.isAllowedInterface("lo0"), "lo0 must be denied by default")
        try expect(!HostLanFilter.isAllowedInterface("ipsec0"), "ipsec0 must be denied")
        try expect(!HostLanFilter.isAllowedInterface("awdl0"), "awdl0 must be denied")
        try expect(!HostLanFilter.isAllowedInterface("llw0"), "llw0 must be denied")

        // IP allow/deny
        try expect(HostLanFilter.isAllowedIPv4("192.168.43.1"), "RFC1918 192.168 allowed")
        try expect(HostLanFilter.isAllowedIPv4("10.0.0.12"), "RFC1918 10 allowed")
        try expect(HostLanFilter.isAllowedIPv4("172.16.0.1"), "RFC1918 172.16 allowed")
        try expect(HostLanFilter.isAllowedIPv4("169.254.12.34"), "link-local allowed")
        try expect(!HostLanFilter.isAllowedIPv4("8.8.8.8"), "public IP denied")
        try expect(!HostLanFilter.isAllowedIPv4("100.64.0.1"), "CGNAT denied")
        try expect(!HostLanFilter.isAllowedIPv4("127.0.0.1"), "loopback denied by default")
    }

    // MARK: - Suite 7: Real Localhost TCP Loopback for x.tether.lan/1

    private static func connectLoopback(port: Int) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = UInt16(port).bigEndian
        sin.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &sin) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 { Darwin.close(fd); return -1 }
        return fd
    }

    private static func suite7LanLoopback() throws {
        let server = HostLanServer(config: HostLanServer.Config(
            handshakeTimeoutMs: 2000,
            idleTimeoutSeconds: 5.0,
            ticketTTLMs: 15_000,
            allowLoopbackForTesting: true
        ))
        defer { server.stopAll() }

        guard let offer = server.openOffer(), let secret = Data(base64URL: offer.secret) else {
            throw Failure(detail: "openOffer failed")
        }

        // 1. Rogue connection A: zero-length framing must be rejected WITHOUT burning ticket
        let rogueZero = connectLoopback(port: offer.port)
        try expect(rogueZero >= 0, "rogue zero connect failed")
        _ = HostLanServer.writeAll(fd: rogueZero, data: Data([0x00, 0x00]))
        var tmp = [UInt8](repeating: 0, count: 16)
        HostLanServer.setSocketTimeout(fd: rogueZero, ms: 1000)
        let rz = Darwin.recv(rogueZero, &tmp, tmp.count, 0)
        Darwin.close(rogueZero)
        try expect(rz <= 0, "rogue zero-length should close")

        // 2. Rogue connection B: wrong ticket secret / tampered tag must be rejected WITHOUT burning ticket
        let rogueBad = connectLoopback(port: offer.port)
        try expect(rogueBad >= 0, "rogue bad connect failed")
        let badKeys = HostLanCrypto.deriveKeys(secret: hostRandomBytes(32), ticketId: offer.ticketId)
        let badSess = HostSecureSession(sendKey: badKeys.c2p, recvKey: badKeys.p2c)
        let badFin = try badSess.seal(channel: HostProto.channelFinish, hostRandomBytes(32))
        _ = HostLanServer.writeAll(fd: rogueBad, data: badFin.encoded())
        HostLanServer.setSocketTimeout(fd: rogueBad, ms: 1000)
        let rb = Darwin.recv(rogueBad, &tmp, tmp.count, 0)
        Darwin.close(rogueBad)
        try expect(rb <= 0, "rogue wrong-ticket should close")
        try expect(server.isListening, "rogue connections must NOT burn the valid ticket")

        // 3. Legitimate client connects with valid ticket, completes mutual 0xFF handshake
        let verifiedSem = DispatchSemaphore(value: 0)
        server.onClientVerified = { verifiedSem.signal() }

        let clientFd = connectLoopback(port: offer.port)
        try expect(clientFd >= 0, "valid client connect failed")
        HostLanServer.setSocketTimeout(fd: clientFd, ms: 3000)

        let keys = HostLanCrypto.deriveKeys(secret: secret, ticketId: offer.ticketId)
        let cSession = HostSecureSession(sendKey: keys.c2p, recvKey: keys.p2c)
        let cProof = HostLanCrypto.clientProof(secret: secret, ticketId: offer.ticketId)
        let pProof = HostLanCrypto.peripheralProof(secret: secret, ticketId: offer.ticketId)

        let finRec = try cSession.seal(channel: HostProto.channelFinish, cProof)
        try expect(HostLanServer.writeAll(fd: clientFd, data: finRec.encoded()), "client write FIN failed")

        var clientReader = HostRecordReader()
        var buf = [UInt8](repeating: 0, count: 65536)
        var serverFin: HostRecord?
        while serverFin == nil {
            let n = Darwin.recv(clientFd, &buf, buf.count, 0)
            try expect(n > 0, "expected server FIN")
            clientReader.append(Data(buf[0..<n]))
            serverFin = try clientReader.next()
        }
        let (finCh, finPl) = try cSession.open(serverFin!)
        try expect(finCh == HostProto.channelFinish && finPl == pProof, "server FIN proof mismatch")
        try expect(verifiedSem.wait(timeout: .now() + 2.0) == .success, "server did not notify verified")
        try expect(!server.isListening, "listener must close immediately after verify")

        // 4. 59-batch ordered burst totaling EXACTLY 1,114,029 B wire
        // Each record overhead: 2(len) + 1(kind) + 8(ctr) + 1(ch) + 16(tag) = 28 B.
        // 58 * 18882 + 18873 = 1,114,029 B wire -> payloads: 58 * 18854 + 1 * 18845
        let batchCount = 59
        let expectedWireBytes = 1_114_029
        var rxWireBytes = 0
        var rxSeqs: [Int] = []
        let rxDone = DispatchSemaphore(value: 0)
        var rxError: String?

        DispatchQueue.global(qos: .userInitiated).async {
            var localBuf = [UInt8](repeating: 0, count: 65536)
            while rxSeqs.count < batchCount {
                let n = Darwin.recv(clientFd, &localBuf, localBuf.count, 0)
                if n <= 0 { rxError = "recv EOF at \(rxSeqs.count)"; break }
                rxWireBytes += n
                clientReader.append(Data(localBuf[0..<n]))
                do {
                    for rec in try clientReader.drain() {
                        let (ch, pl) = try cSession.open(rec)
                        if ch != HostProto.channelControl { rxError = "bad ch"; break }
                        let seq = Int(pl[0])
                        rxSeqs.append(seq)
                    }
                } catch {
                    rxError = "drain error: \(error)"
                    break
                }
            }
            rxDone.signal()
        }

        for i in 0..<batchCount {
            let payloadLen = (i < 58) ? 18854 : 18845
            var payload = Data(repeating: UInt8(i & 0x7f), count: payloadLen)
            payload[0] = UInt8(i)
            try expect(server.trySendBulk(payload), "trySendBulk failed on batch \(i)")
        }
        try expect(rxDone.wait(timeout: .now() + 5.0) == .success, "59-batch recv timed out")
        try expect(rxError == nil, "59-batch rxError: \(rxError ?? "")")
        try expect(rxSeqs == Array(0..<batchCount), "59-batch out of order")
        try expect(rxWireBytes == expectedWireBytes, "59-batch wire bytes \(rxWireBytes) != \(expectedWireBytes)")

        // 5. Mid-stream close -> trySendBulk returns false
        Darwin.shutdown(clientFd, SHUT_RDWR)
        Darwin.close(clientFd)
        var detectedFalse = false
        let probe = Data(repeating: 0x41, count: 4096)
        for _ in 0..<64 {
            if !server.trySendBulk(probe) {
                detectedFalse = true
                break
            }
            usleep(5_000)
        }
        try expect(detectedFalse, "trySendBulk did not return false after client close")

        // 6. Idle auto-close (150 ms)
        let idleServer = HostLanServer(config: HostLanServer.Config(
            handshakeTimeoutMs: 2000,
            idleTimeoutSeconds: 0.15,
            ticketTTLMs: 10_000,
            allowLoopbackForTesting: true
        ))
        defer { idleServer.stopAll() }
        let closedSem = DispatchSemaphore(value: 0)
        idleServer.onClosed = { closedSem.signal() }
        guard let offer2 = idleServer.openOffer(), let sec2 = Data(base64URL: offer2.secret) else {
            throw Failure(detail: "idle openOffer failed")
        }
        let fd2 = connectLoopback(port: offer2.port)
        try expect(fd2 >= 0, "idle connect failed")
        defer { Darwin.close(fd2) }
        let k2 = HostLanCrypto.deriveKeys(secret: sec2, ticketId: offer2.ticketId)
        let cs2 = HostSecureSession(sendKey: k2.c2p, recvKey: k2.p2c)
        let f2 = try cs2.seal(channel: HostProto.channelFinish, HostLanCrypto.clientProof(secret: sec2, ticketId: offer2.ticketId))
        _ = HostLanServer.writeAll(fd: fd2, data: f2.encoded())
        HostLanServer.setSocketTimeout(fd: fd2, ms: 1000)
        _ = Darwin.recv(fd2, &buf, buf.count, 0) // read server FIN
        try expect(closedSem.wait(timeout: .now() + 1.5) == .success, "idle auto-close did not fire within 1.5 s")
    }

    // MARK: - Suite 8: Opus 16 kHz Mono 20 ms Round-Trip + PLC Conceal

    private static func suite8OpusRoundTrip() throws {
        guard let enc = HostOpusEncoder(rate: 16000, bitrate: 32000, complexity: 3),
              let dec = HostOpusDecoder(rate: 16000) else {
            throw Failure(detail: "failed to init Opus encoder/decoder")
        }
        let frameSamples = 320 // 20 ms at 16 kHz
        var pcm = [Int16](repeating: 0, count: frameSamples)
        for frameIdx in 0..<50 {
            for i in 0..<frameSamples {
                let t = Double(frameIdx * frameSamples + i) / 16000.0
                pcm[i] = Int16(12000.0 * sin(2.0 * Double.pi * 440.0 * t))
            }
            let packet = enc.encode(pcm)
            try expect(!packet.isEmpty, "Opus encode returned empty on frame \(frameIdx)")
            let decoded = dec.decode(packet)
            try expect(decoded.count == frameSamples, "Opus decode returned \(decoded.count) samples")
        }
        let plc = dec.conceal(samples: frameSamples)
        try expect(plc.count == frameSamples, "Opus PLC returned \(plc.count) samples")
    }

    // MARK: - Suite 9: SimEnumerator Radio Mapping & iOS 16.4+ Carrier Fallback

    private static func suite9SimEnumerator() throws {
        try expect(SimEnumerator.mapRadioTechnology("GPRS") == "2G", "GPRS -> 2G")
        try expect(SimEnumerator.mapRadioTechnology("Edge") == "E", "Edge -> E")
        try expect(SimEnumerator.mapRadioTechnology("WCDMA") == "3G", "WCDMA -> 3G")
        try expect(SimEnumerator.mapRadioTechnology("LTE") == "LTE", "LTE -> LTE")
        try expect(SimEnumerator.mapRadioTechnology("NRNSA") == "5G", "NRNSA -> 5G")
        try expect(SimEnumerator.mapRadioTechnology("NR") == "5G", "NR -> 5G")

        let profiles: [Int: SimEnumerator.UserSimProfile] = [
            0: SimEnumerator.UserSimProfile(slot: 0, carrier: "همراه اول"),
            1: SimEnumerator.UserSimProfile(slot: 1, carrier: "Irancell")
        ]
        try expect(SimEnumerator.resolveCarrierName(raw: "--", slot: 0, profiles: profiles) == "همراه اول", "slot 0 -- fallback")
        try expect(SimEnumerator.resolveCarrierName(raw: "", slot: 1, profiles: profiles) == "Irancell", "slot 1 empty fallback")
        try expect(SimEnumerator.resolveCarrierName(raw: "T-Mobile", slot: 0, profiles: profiles) == "T-Mobile", "valid carrier preserved")
    }

    // MARK: - Suite 10: ScheduleValidator + Encrypted HostStore + URL Ingest

    private static func suite10ScheduleStoreIngest() throws {
        let now = Date(timeIntervalSince1970: 1_763_800_000)
        try expect(HostScheduleValidator.validate(to: "+98912", body: "hi", at: now.addingTimeInterval(30), now: now) == .inPast, "<60s rejected")
        try expect(HostScheduleValidator.validate(to: "+98912", body: "hi", at: now.addingTimeInterval(401 * 86400), now: now) == .tooFar, ">400d rejected")
        try expect(HostScheduleValidator.validate(to: "+98912", body: String(repeating: "a", count: 5001), at: now.addingTimeInterval(120), now: now) == .bodyTooLong, ">5000 UTF-16 rejected")
        try expect(HostScheduleValidator.validate(to: "+98912", body: String(repeating: "a", count: 5000), at: now.addingTimeInterval(120), now: now) == nil, "5000 UTF-16 allowed")
        try expect(HostScheduleValidator.validate(to: "+98912", body: "hi", at: now.addingTimeInterval(120), now: now, pendingCount: 50, isReplacement: false) == .queueFull, "50 pending rejected for new")
        try expect(HostScheduleValidator.validate(to: "+98912", body: "hi", at: now.addingTimeInterval(120), now: now, pendingCount: 50, isReplacement: true) == nil, "same-id replacement allowed at 50")

        // Encrypted store round-trip
        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-selftest-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let store1 = HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.key")
        let saved = store1.ingestSms(addr: "+989121234567", body: "کد تایید شما: ۵۳۲۱۸")
        let rawOnDisk = try Data(contentsOf: tmpFile)
        try expect(String(data: rawOnDisk, encoding: .utf8)?.contains("۵۳۲۱۸") != true, "store must be encrypted at rest")

        let store2 = HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.key")
        let loaded = store2.smsAfter(id: 0)
        try expect(loaded.count == 1 && loaded[0] == saved, "encrypted store reload mismatch")

        // URL ingest parsing (Persian UTF-8 + imessage=1 + attachment)
        var comps = URLComponents(string: "tetherhost://ingest")!
        comps.queryItems = [
            URLQueryItem(name: "from", value: "+989120001122"),
            URLQueryItem(name: "body", value: "سلام دنیا ۱۲۳۴۵"),
            URLQueryItem(name: "imessage", value: "1"),
            URLQueryItem(name: "attachment", value: "photo.jpg")
        ]
        guard let parsed = HostIngestURLParser.parse(comps.url!) else {
            throw Failure(detail: "URL ingest parse failed")
        }
        try expect(parsed.from == "+989120001122" && parsed.body == "سلام دنیا ۱۲۳۴۵" && parsed.isIMessage && parsed.attachment == "photo.jpg", "parsed ingest mismatch")
    }

    // MARK: - Suite 11: BLE Service & Characteristics + Priority Queue

    private static func suite11BleServiceAndQueue() throws {
        let testPSM: UInt16 = 0x00C2
        let built = HostBlePeripheral.makeService(psm: testPSM)
        try expect(built.service.uuid == HostBleUUID.service, "service UUID mismatch")
        try expect(built.service.characteristics?.count == 4, "expected 4 characteristics")

        // Zero encrypted permissions on all 4 characteristics
        let chars = [built.psmChar, built.rxChar, built.txChar, built.wakeChar]
        for ch in chars {
            try expect(!ch.permissions.contains(.readEncryptionRequired), "\(ch.uuid) has readEncryptionRequired")
            try expect(!ch.permissions.contains(.writeEncryptionRequired), "\(ch.uuid) has writeEncryptionRequired")
        }
        try expect(built.psmChar.value == Data([0xC2, 0x00]), "PSM must be little-endian uint16")
        try expect(HostBlePeripheral.makeService(psm: 0).psmChar.value == nil, "PSM=0 must use dynamic read value")
        try expect(HostBlePeripheral.psmReadResponse(publishedPSM: 0x00C0, offset: 0) == Data([0xC0, 0x00]), "dynamic PSM read offset 0 mismatch")
        try expect(HostBlePeripheral.psmReadResponse(publishedPSM: 0x00C0, offset: 1) == Data([0x00]), "dynamic PSM read offset 1 mismatch")
        try expect(HostBlePeripheral.psmReadResponse(publishedPSM: 0x00C0, offset: 3) == nil, "dynamic PSM read out-of-bounds must be nil")
        try expect(HostBlePeripheral.psmReadResponse(publishedPSM: 0, offset: 0) == Data(), "PSM=0 dynamic read must be empty")
        try expect(built.rxChar.properties == [.writeWithoutResponse], "RX must be writeWithoutResponse")
        try expect(built.txChar.properties == [.notify] && built.txChar.permissions.isEmpty, "TX must be notify with empty permissions")
        try expect(built.wakeChar.properties == [.notify] && built.wakeChar.permissions.isEmpty, "Wake must be notify with empty permissions")

        // Active pairing code must persist across language-switch VC rebuilds
        let id = HostIdentity(serviceName: "app.tether.host.selftest.preserve")
        let opened = id.openPairingWindow()
        let current = id.currentPairingCode()
        try expect(current?.code.token == opened.code.token, "active pairing token must persist across UI rebuilds")

        // Priority queue: call.state (.urgent) jumps ahead of bulk
        let q = HostOutboundQueue()
        q.enqueue(HostOutboundQueue.Item(priority: .bulk, data: Data("bulk1".utf8), label: "bulk1"))
        q.enqueue(HostOutboundQueue.Item(priority: .bulk, data: Data("bulk2".utf8), label: "bulk2"))
        q.enqueue(HostOutboundQueue.Item(priority: .urgent, data: Data("call.state".utf8), label: "call.state"))
        let first = q.dequeue()
        try expect(first?.label == "call.state", "urgent call.state must dequeue ahead of bulk")
    }

    // MARK: - Suite 12: HostHub Protocol Smoke Test

    private static func suite12HubSmoke() throws {
        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-hub-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let hub = HostHub(
            identity: HostIdentity(serviceName: "app.tether.host.selftest.id"),
            store: HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.hubkey")
        )
        _ = hub.store.ingestSms(addr: "+15550199", body: "Hello Tether")

        func sendAndCapture(_ reqData: Data) -> [HostMessageHeader] {
            var out: [HostMessageHeader] = []
            hub.handleControlMessage(data: reqData, transport: "memory") { respData, _, _ in
                if let hdr = try? HostControl.header(respData) { out.append(hdr) }
            }
            return out
        }

        // ping -> pong
        let pongs = sendAndCapture(try HostControl.encode(HostMsgType.ping, HostPingBody(ts: 12345), id: 1))
        try expect(pongs.count == 1 && pongs[0].t == HostMsgType.pong && pongs[0].re == 1, "ping->pong failed")

        // sync -> batches + status
        let syncReplies = sendAndCapture(try HostControl.encode(HostMsgType.sync, HostSyncBody(caps: HostHub.advertisedCaps), id: 2))
        let types = Set(syncReplies.map { $0.t })
        for expected in [HostMsgType.smsBatch, HostMsgType.callsBatch, HostMsgType.contactsBatch,
                         HostMsgType.syncIds, HostMsgType.lists, HostMsgType.smsScheduled,
                         HostMsgType.smsUnread, HostMsgType.status] {
            try expect(types.contains(expected), "sync missing \(expected)")
        }

        // x.tether.echo
        var echoBody: HostEchoReply?
        hub.handleControlMessage(data: try HostControl.encode(HostMsgType.extEcho, HostEchoRequest(ts: 999, data: "ok"), id: 3), transport: "l2cap") { d, _, _ in
            echoBody = try? HostControl.body(HostEchoReply.self, from: d)
        }
        try expect(echoBody?.ts == 999 && echoBody?.data == "ok" && echoBody?.via == "l2cap", "echo reply mismatch")

        // ussd.send -> ussd.result (ok: false, session: false)
        var ussdRes: HostUssdResult?
        hub.handleControlMessage(data: try HostControl.encode(HostMsgType.ussdSend, HostUssdSend(code: "*140#"), id: 4), transport: "l2cap") { d, _, _ in
            ussdRes = try? HostControl.body(HostUssdResult.self, from: d)
        }
        try expect(ussdRes?.ok == false && ussdRes?.session == false && (ussdRes?.err?.isEmpty == false), "ussd.result mismatch")

        // sms.schedule & sms.unschedule
        let futureAt = Int64((Date().timeIntervalSince1970 + 3600) * 1000)
        var schedRes: HostSmsScheduled?
        hub.handleControlMessage(data: try HostControl.encode(HostMsgType.smsSchedule, HostSmsSchedule(id: "s1", to: "+1555", body: "later", at: futureAt), id: 5), transport: "l2cap") { d, _, _ in
            schedRes = try? HostControl.body(HostSmsScheduled.self, from: d)
        }
        try expect(schedRes?.items.count == 1 && schedRes?.err == nil, "sms.schedule failed")

        var unschedRes: HostSmsScheduled?
        hub.handleControlMessage(data: try HostControl.encode(HostMsgType.smsUnschedule, HostSmsUnschedule(id: "s1"), id: 6), transport: "l2cap") { d, _, _ in
            unschedRes = try? HostControl.body(HostSmsScheduled.self, from: d)
        }
        try expect(unschedRes?.items.isEmpty == true, "sms.unschedule failed")
    }

    // MARK: - Suite 13: HostLanguage EN/FA Switching + Offscreen UIKit Layout in LTR (en) & RTL (fa)

    private static func suite13UIKitLayout() throws {
        // Save and restore any pre-existing language preference
        let savedRaw = UserDefaults.standard.string(forKey: HostLanguage.defaultsKey)
        defer {
            if let savedRaw = savedRaw, let lang = HostLanguage(rawValue: savedRaw) {
                HostLanguage.current = lang
            } else {
                HostLanguage.resetToDefault()
            }
        }

        HostLanguage.resetToDefault()
        try expect(HostLanguage.current == .en, "HostLanguage must default to .en")
        try expect(!HostLanguage.current.isRTL, "English must be LTR")
        try expect(HostLanguage.localized("tab.home") == "Host", "en tab.home mismatch: \(HostLanguage.localized("tab.home"))")

        HostLanguage.current = .fa
        try expect(HostLanguage.current == .fa && HostLanguage.current.isRTL, "Persian must be RTL")
        try expect(HostLanguage.localized("tab.home") == "میزبان", "fa tab.home mismatch: \(HostLanguage.localized("tab.home"))")

        HostLanguage.current = .en
        try expect(HostLanguage.current == .en && !HostLanguage.current.isRTL, "switching back to .en failed")
        try expect(HostLanguage.localized("tab.home") == "Host", "en tab.home after restore mismatch")

        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-ui-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let hub = HostHub(
            identity: HostIdentity(serviceName: "app.tether.host.selftest.ui"),
            store: HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.uikey")
        )
        let callBridge = HostCallBridge()

        let directions: [(HostLanguage, UISemanticContentAttribute)] = [(.en, .forceLeftToRight), (.fa, .forceRightToLeft)]
        for (lang, dir) in directions {
            HostLanguage.current = lang
            let vcs: [UIViewController] = [
                HomePairingViewController(hub: hub),
                SimTelemetryViewController(hub: hub),
                ShortcutsWizardViewController(hub: hub),
                PocketAwakeViewController(hub: hub),
                VoipCallViewController(hub: hub, callBridge: callBridge)
            ]
            for vc in vcs {
                vc.view.semanticContentAttribute = dir
                vc.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
                vc.loadViewIfNeeded()
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
                try expect(vc.view.bounds.width == 375 && vc.view.bounds.height == 667, "invalid bounds for \(type(of: vc))")
            }
        }
    }

    // MARK: - Suite 14: Clipboard Ingest Formats (A1/A2/B/C) + Outbound Rejection + 60 s FNV-1a Dedup + Hub Push

    private static func suite14ClipboardIngestAndDedup() throws {
        // Outbound envelope must NEVER be self-ingested
        let outEnv = HostOutboundEnvelope(to: "+15550199", body: "Hello outbound").encoded()
        try expect(HostClipboardParser.parse(outEnv) == nil, "outbound marker must be rejected")
        try expect(HostClipboardParser.parse("   \n\t  ") == nil, "whitespace must be rejected")

        // Format A1: Wizard Recommended Marker with Persian OTP + newlines + emojis
        let a1Raw = "TETHER_INBOUND_V1\n+989120001122\nبانک نمونه 🏦\nکد تایید شما: ۵۳۲۱۸\nمعتبر ۲ دقیقه"
        guard let a1 = HostClipboardParser.parse(a1Raw) else { throw Failure(detail: "Format A1 parse failed") }
        try expect(a1.hasMarker, "A1 must set hasMarker=true")
        try expect(a1.payload.from == "+989120001122", "A1 sender mismatch")
        try expect(a1.payload.body == "بانک نمونه 🏦\nکد تایید شما: ۵۳۲۱۸\nمعتبر ۲ دقیقه", "A1 multiline Persian body mismatch")

        // Format A2: Implicit sender header (phone, email, From:)
        guard let a2Phone = HostClipboardParser.parse("+15550142\nOTP: 482913") else { throw Failure(detail: "A2 phone failed") }
        try expect(!a2Phone.hasMarker && a2Phone.payload.from == "+15550142" && a2Phone.payload.body == "OTP: 482913", "A2 phone mismatch")

        guard let a2Email = HostClipboardParser.parse("alice@example.com\nSee you soon 👋") else { throw Failure(detail: "A2 email failed") }
        try expect(a2Email.payload.from == "alice@example.com" && a2Email.payload.isIMessage && a2Email.payload.body == "See you soon 👋", "A2 email mismatch")

        guard let a2From = HostClipboardParser.parse("From: BankAlert\nCode: 7741") else { throw Failure(detail: "A2 From failed") }
        try expect(a2From.payload.from == "BankAlert" && a2From.payload.body == "Code: 7741", "A2 From mismatch")

        // Format B: JSON
        let bRaw = #"{"sender":"bob@example.com","body":"رمز پویا: ۸۲۷۱۶۳ 🔐","isIMessage":true}"#
        guard let bRes = HostClipboardParser.parse(bRaw) else { throw Failure(detail: "Format B JSON failed") }
        try expect(bRes.hasMarker && bRes.payload.from == "bob@example.com" && bRes.payload.isIMessage && bRes.payload.body == "رمز پویا: ۸۲۷۱۶۳ 🔐", "Format B mismatch")

        // Format C: Raw manual copy from Apple Messages
        let cRaw = "کد ورود شما: ٠١٢-٣٤٥\nخط دوم 🚀"
        guard let cRes = HostClipboardParser.parse(cRaw) else { throw Failure(detail: "Format C failed") }
        try expect(!cRes.hasMarker && cRes.payload.from == "Clipboard" && cRes.payload.body == cRaw, "Format C mismatch")

        // 60-second FNV-1a 64-bit deduplicator
        let dedup = HostIngestDeduplicator(windowSeconds: 60.0)
        let t0 = Date(timeIntervalSince1970: 1_763_800_000)
        try expect(dedup.shouldAccept(sender: "+15550142", body: "OTP 482913", now: t0), "first message must be accepted")
        try expect(!dedup.shouldAccept(sender: "+15550142", body: "OTP 482913", now: t0.addingTimeInterval(30)), "duplicate within 60 s must be rejected")
        try expect(dedup.shouldAccept(sender: "+15550142", body: "OTP 482913", now: t0.addingTimeInterval(61)), "same message after 61 s must be accepted")

        // HostHub.ingestClipboardText pushes sms.new + sms.batch + sms.unread and deduplicates repeat
        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-clip-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let hub = HostHub(
            identity: HostIdentity(serviceName: "app.tether.host.selftest.clip"),
            store: HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.clipkey")
        )
        var pushedTypes: [String] = []
        hub.onPushControlObserver = { data, _, _ in
            if let hdr = try? HostControl.header(data) { pushedTypes.append(hdr.t) }
        }

        let r1 = hub.ingestClipboardText(a1Raw, now: t0)
        guard case .ingested(let sms1) = r1.outcome else { throw Failure(detail: "expected ingested") }
        try expect(r1.hasMarker && sms1.addr == "+989120001122", "hub clipboard ingest mismatch")
        try expect(pushedTypes.contains(HostMsgType.smsNew), "missing sms.new push")
        try expect(pushedTypes.contains(HostMsgType.smsBatch), "missing sms.batch push")
        try expect(pushedTypes.contains(HostMsgType.smsUnread), "missing sms.unread push")

        pushedTypes.removeAll()
        let r2 = hub.ingestClipboardText(a1Raw, now: t0.addingTimeInterval(15))
        try expect(r2.outcome == .duplicate && pushedTypes.isEmpty, "duplicate within 60 s must not re-push")

        let r3 = hub.ingestClipboardText(outEnv, now: t0.addingTimeInterval(20))
        try expect(r3.outcome == .ignored, "outbound envelope must return .ignored")
    }

    // MARK: - Suite 15: Outbound TetherSend Envelope + Resume Parsing + Completion Push

    private static func suite15OutboundTetherSendAndResume() throws {
        let orig = HostOutboundEnvelope(to: "+989120001122", body: "سلام دنیا 🌍\nخط دوم متن خروجی")
        let encoded = orig.encoded()
        try expect(encoded.hasPrefix("TETHER_OUTBOUND_V1\n+989120001122\n"), "outbound envelope prefix mismatch")
        let parsed = HostOutboundEnvelope.parse(encoded)
        try expect(parsed == orig, "outbound envelope roundtrip mismatch")

        guard let shortcutURL = HostOutboundEnvelope.shortcutURL() else { throw Failure(detail: "nil shortcutURL") }
        try expect(shortcutURL.absoluteString == "shortcuts://run-shortcut?name=TetherSend&input=clipboard",
                   "shortcutURL mismatch: \(shortcutURL.absoluteString)")

        let resumeURL = URL(string: "tetherhost://resume?status=sent&id=msg-42")!
        guard let evt = HostResumeEvent.parse(resumeURL) else { throw Failure(detail: "resume URL parse failed") }
        try expect(evt.status == .sent && evt.id == "msg-42", "resume event fields mismatch")

        let resumeNoId = URL(string: "tetherhost://resume?status=cancelled")!
        guard let evt2 = HostResumeEvent.parse(resumeNoId) else { throw Failure(detail: "resume cancelled failed") }
        try expect(evt2.status == .cancelled && evt2.id == nil, "resume cancelled mismatch")

        // Outbound completion updates store (box: 2) and pushes sms.batch
        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-out-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let hub = HostHub(
            identity: HostIdentity(serviceName: "app.tether.host.selftest.out"),
            store: HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.outkey")
        )
        var pushedTypes: [String] = []
        hub.onPushControlObserver = { data, _, _ in
            if let hdr = try? HostControl.header(data) { pushedTypes.append(hdr.t) }
        }

        let bridge = HostMessagingBridge()
        bridge.hub = hub
        var gotResult: HostSmsResult?
        bridge.beginPendingShortcutForTesting(id: "msg-42", to: orig.to, body: orig.body, sub: 1) { res in
            gotResult = res
        }
        bridge.handleResume(evt)

        try expect(gotResult?.ok == true && gotResult?.state == "sent", "outbound resume completion mismatch")
        let stored = hub.store.smsAfter(id: 0)
        try expect(stored.count == 1 && stored[0].box == 2 && stored[0].addr == orig.to && stored[0].body == orig.body, "sent SMS not stored")
        try expect(pushedTypes.contains(HostMsgType.smsBatch), "outbound resume must push sms.batch")
    }

    // MARK: - Suite 16: OS-Aware Shortcuts Wizard Render (iOS 15 & iOS 17+ across EN LTR & FA RTL)

    private static func suite16iOS15ShortcutsWizardRender() throws {
        try expect(ShortcutsWizardViewController.GuideMode.defaultMode(majorVersion: 15) == .ios15, "iOS 15 must default to .ios15")
        try expect(ShortcutsWizardViewController.GuideMode.defaultMode(majorVersion: 16) == .ios15, "iOS 16 must default to .ios15")
        try expect(ShortcutsWizardViewController.GuideMode.defaultMode(majorVersion: 17) == .ios17Plus, "iOS 17 must default to .ios17Plus")
        try expect(ShortcutsWizardViewController.GuideMode.defaultMode(majorVersion: 27) == .ios17Plus, "iOS 27 must default to .ios17Plus")

        let savedRaw = UserDefaults.standard.string(forKey: HostLanguage.defaultsKey)
        defer {
            if let savedRaw = savedRaw, let lang = HostLanguage(rawValue: savedRaw) {
                HostLanguage.current = lang
            } else {
                HostLanguage.resetToDefault()
            }
        }

        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-wiz-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let hub = HostHub(
            identity: HostIdentity(serviceName: "app.tether.host.selftest.wiz"),
            store: HostStore(fileURL: tmpFile, keyTag: "app.tether.host.selftest.wizkey")
        )

        let langs: [(HostLanguage, UISemanticContentAttribute)] = [(.en, .forceLeftToRight), (.fa, .forceRightToLeft)]
        let modes: [ShortcutsWizardViewController.GuideMode] = [.ios15, .ios17Plus]

        for (lang, attr) in langs {
            HostLanguage.current = lang
            for mode in modes {
                let vc = ShortcutsWizardViewController(hub: hub, initialMode: mode)
                vc.view.semanticContentAttribute = attr
                vc.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
                vc.loadViewIfNeeded()
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
                try expect(vc.view.bounds.width == 375 && vc.view.bounds.height == 667, "wizard bounds mismatch")
                let text = vc.renderedStepTextSummary
                try expect(!text.isEmpty, "wizard step summary empty")
                if mode == .ios15 {
                    try expect(text.contains("ingest-clipboard"), "iOS 15 guide (\(lang.rawValue)) missing ingest-clipboard")
                    try expect(text.contains("resume?status=sent"), "iOS 15 guide (\(lang.rawValue)) missing resume?status=sent")
                    try expect(text.contains("\" \""), "iOS 15 guide (\(lang.rawValue)) missing space trigger trick")
                }
            }
        }
    }
}
#endif
