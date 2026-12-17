#if DEBUG
import Darwin
import Foundation
import MachO

/// On-device performance benchmark invoked via `--benchmark` launch argument.
public enum HostBenchmark {
    private struct BenchReport: Encodable {
        let p256_handshake_ms: Double
        let p256_handshake_legacy_ms: Double
        let aes_gcm_cryptokit_mb_s: Double
        let aes_gcm_legacy_mb_s: Double
        let lan_59batch_total_ms: Double
        let lan_59batch_mb_s: Double
        let lan_59batch_xfer_ms: Double
        let lan_rst_fallback_ms: Double
        let opus_1000frames_ms: Double
        let clipboard_parse_dedup_1000_ms: Double
        let resident_memory_mb: Double
        let startup_to_bench_ms: Double
    }

    public static func runAllAndExit() {
        let startupMs = (CFAbsoluteTimeGetCurrent() - AppDelegate.launchTimestamp) * 1000.0

        let p256CkMs = benchP256Handshake(forceLegacy: false, iterations: 10)
        let p256LegacyMs = benchP256Handshake(forceLegacy: true, iterations: 5)
        let gcmCkMbS = benchAESGCM(forceLegacy: false, blocks: 64, blockSize: 16384)
        let gcmLegacyMbS = benchAESGCM(forceLegacy: true, blocks: 32, blockSize: 16384)
        let (lanTotalMs, lanXferMs, lanMbS, lanRstMs) = benchLan59Batch()
        let opusMs = benchOpus1000Frames()
        let clipboardMs = benchClipboardParseDedup1000()
        let memMb = currentResidentMemoryMB()

        HostCrypto.forceLegacyCrypto = false

        let report = BenchReport(
            p256_handshake_ms: round2(p256CkMs),
            p256_handshake_legacy_ms: round2(p256LegacyMs),
            aes_gcm_cryptokit_mb_s: round2(gcmCkMbS),
            aes_gcm_legacy_mb_s: round2(gcmLegacyMbS),
            lan_59batch_total_ms: round2(lanTotalMs),
            lan_59batch_mb_s: round2(lanMbS),
            lan_59batch_xfer_ms: round2(lanXferMs),
            lan_rst_fallback_ms: round2(lanRstMs),
            opus_1000frames_ms: round2(opusMs),
            clipboard_parse_dedup_1000_ms: round2(clipboardMs),
            resident_memory_mb: round2(memMb),
            startup_to_bench_ms: round2(startupMs)
        )

        let jsonStr: String
        if let data = try? HostJSON.encode(report), let s = String(data: data, encoding: .utf8) {
            jsonStr = s
        } else {
            jsonStr = "{}"
        }

        let output = "[BENCH_JSON_START]\n\(jsonStr)\n[BENCH_JSON_END]"
        print(output)
        NSLog("%@", output)
        fflush(stdout)
        fflush(stderr)
        usleep(100_000)
        exit(0)
    }

    private static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    private static func benchP256Handshake(forceLegacy: Bool, iterations: Int) -> Double {
        HostCrypto.forceLegacyCrypto = forceLegacy
        defer { HostCrypto.forceLegacyCrypto = false }
        let sP = HostPrivateKey()
        let sC = HostPrivateKey()
        let token = hostRandomBytes(16)

        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let central = HostCentralHandshake(staticKey: sC, peerStatic: sP.publicKeyX963, token: token)
            let peripheral = HostPeripheralHandshake(staticKey: sP)
            let hello = central.hello()
            if let ack = try? peripheral.receiveHello(hello, paired: nil, token: token),
               let (cs, finC) = try? central.receive(ack),
               let (_, finP) = try? peripheral.receiveFinish(finC),
               let keys = central.keys {
                try? HostCentralHandshake.verifyFinish(cs, keys: keys, record: finP)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return elapsedMs / Double(max(1, iterations))
    }

    private static func benchAESGCM(forceLegacy: Bool, blocks: Int, blockSize: Int) -> Double {
        HostCrypto.forceLegacyCrypto = forceLegacy
        defer { HostCrypto.forceLegacyCrypto = false }
        let key = hostRandomBytes(32)
        let payload = Data(repeating: 0x5A, count: blockSize)
        let sender = HostSecureSession(sendKey: key, recvKey: key)
        let receiver = HostSecureSession(sendKey: key, recvKey: key)

        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<blocks {
            if let rec = try? sender.seal(channel: HostProto.channelControl, payload) {
                _ = try? receiver.open(rec)
            }
        }
        let elapsed = max(0.0001, CFAbsoluteTimeGetCurrent() - t0)
        // Counts both seal and open bytes processed
        let totalMB = Double(blocks * blockSize * 2) / (1024.0 * 1024.0)
        return totalMB / elapsed
    }

    private static func benchLan59Batch() -> (totalMs: Double, xferMs: Double, mbPerSec: Double, rstFallbackMs: Double) {
        HostCrypto.forceLegacyCrypto = false
        let server = HostLanServer(config: HostLanServer.Config(
            handshakeTimeoutMs: 2000,
            idleTimeoutSeconds: 10.0,
            ticketTTLMs: 15_000,
            allowLoopbackForTesting: true
        ))
        defer { server.stopAll() }

        let tStart = CFAbsoluteTimeGetCurrent()
        guard let offer = server.openOffer(), let secret = Data(base64URL: offer.secret) else {
            return (0, 0, 0, 0)
        }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return (0, 0, 0, 0) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = UInt16(offer.port).bigEndian
        sin.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &sin) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { Darwin.close(fd); return (0, 0, 0, 0) }

        let keys = HostLanCrypto.deriveKeys(secret: secret, ticketId: offer.ticketId)
        let cSession = HostSecureSession(sendKey: keys.c2p, recvKey: keys.p2c)
        let verifiedSem = DispatchSemaphore(value: 0)
        server.onClientVerified = { verifiedSem.signal() }

        if let fin = try? cSession.seal(channel: HostProto.channelFinish, HostLanCrypto.clientProof(secret: secret, ticketId: offer.ticketId)) {
            _ = HostLanServer.writeAll(fd: fd, data: fin.encoded())
        }

        var reader = HostRecordReader()
        var buf = [UInt8](repeating: 0, count: 65536)
        var gotFin = false
        while !gotFin {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            reader.append(Data(buf[0..<n]))
            if let r = try? reader.next(), let _ = try? cSession.open(r) { gotFin = true }
        }
        _ = verifiedSem.wait(timeout: .now() + 2.0)

        let batchCount = 59
        let tXferStart = CFAbsoluteTimeGetCurrent()
        let rxDone = DispatchSemaphore(value: 0)
        var wireBytes = 0

        DispatchQueue.global(qos: .userInitiated).async {
            var rbuf = [UInt8](repeating: 0, count: 65536)
            var count = 0
            while count < batchCount {
                let n = Darwin.recv(fd, &rbuf, rbuf.count, 0)
                if n <= 0 { break }
                wireBytes += n
                reader.append(Data(rbuf[0..<n]))
                if let recs = try? reader.drain() {
                    for rec in recs {
                        if (try? cSession.open(rec)) != nil { count += 1 }
                    }
                }
            }
            rxDone.signal()
        }

        let payload58 = Data(repeating: 0x33, count: 18854)
        let payloadLast = Data(repeating: 0x44, count: 18845)
        for i in 0..<batchCount {
            _ = server.trySendBulk(i < 58 ? payload58 : payloadLast)
        }
        _ = rxDone.wait(timeout: .now() + 5.0)
        let tXferEnd = CFAbsoluteTimeGetCurrent()

        let xferSec = max(0.0001, tXferEnd - tXferStart)
        let totalMs = (tXferEnd - tStart) * 1000.0
        let xferMs = xferSec * 1000.0
        let mbPerSec = (Double(wireBytes) / (1024.0 * 1024.0)) / xferSec

        // Measure RST fallback detection time
        var lingerVal = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &lingerVal, socklen_t(MemoryLayout<linger>.size))
        let tRst0 = CFAbsoluteTimeGetCurrent()
        Darwin.close(fd)
        let probe = Data(repeating: 0x55, count: 4096)
        for _ in 0..<64 {
            if !server.trySendBulk(probe) { break }
            usleep(1000)
        }
        let rstMs = (CFAbsoluteTimeGetCurrent() - tRst0) * 1000.0

        return (totalMs, xferMs, mbPerSec, rstMs)
    }

    private static func benchOpus1000Frames() -> Double {
        guard let enc = HostOpusEncoder(rate: 16000, bitrate: 32000, complexity: 3),
              let dec = HostOpusDecoder(rate: 16000) else { return 0 }
        let frameSamples = 320
        var pcm = [Int16](repeating: 0, count: frameSamples)
        for i in 0..<frameSamples {
            pcm[i] = Int16(10000.0 * sin(2.0 * Double.pi * 440.0 * Double(i) / 16000.0))
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<1000 {
            let pkt = enc.encode(pcm)
            _ = dec.decode(pkt)
        }
        return (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    }

    private static func benchClipboardParseDedup1000() -> Double {
        let dedup = HostIngestDeduplicator(windowSeconds: 60.0)
        let t0 = CFAbsoluteTimeGetCurrent()
        let baseNow = Date(timeIntervalSince1970: 1_763_800_000)
        for i in 0..<1000 {
            let sample: String
            switch i % 4 {
            case 0:
                sample = "TETHER_INBOUND_V1\n+989120001122\nبانک نمونه\nکد تایید: \(100000 + i)"
            case 1:
                sample = "+15550199\nVerification code: \(200000 + i)"
            case 2:
                sample = "{\"sender\":\"user\(i)@example.com\",\"body\":\"رمز پویا: \(300000 + i)\",\"isIMessage\":true}"
            default:
                sample = "پیام آزمایشی شماره \(i) 🚀"
            }
            if let parsed = HostClipboardParser.parse(sample) {
                _ = dedup.shouldAccept(sender: parsed.payload.from, body: parsed.payload.body, now: baseNow)
            }
        }
        return (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    }

    private static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), iptr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
#endif
