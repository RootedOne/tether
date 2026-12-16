import XCTest
@testable import TetherCore

final class TelemetryExtensionTests: XCTestCase {
    private final class Port: ExtensionPort {
        var transport = "l2cap", inCall = false
        var sent: [Data] = []
        func send(_ type: String, _ body: any Encodable, expectReply: Bool, re: Int?) -> Int? {
            let encoded = try! Control.encode(type, body, id: expectReply ? 700 + sent.count : nil, re: re)
            sent.append(encoded)
            return expectReply ? (700 + sent.count - 1) : 0
        }
        func lastHeader() throws -> MessageHeader { try Control.header(try XCTUnwrap(sent.last)) }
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

    func testCanonicalBytesMatchKotlinAndSharedFixtures() throws {
        let ext = try XCTUnwrap(try ContractFixtures.extensions()[Ext.telemetry])
        let fullData = try XCTUnwrap(ext.variants["full"])
        let full = try JSONDecoder().decode(TelemetryDelta.self, from: fullData)
        let fullJson = String(data: try full.canonicalData(), encoding: .utf8)
        XCTAssertEqual(
            fullJson,
            #"{"bat":82,"chg":true,"eco":false,"ecoTh":15,"hlp":"alive","hs":true,"seq":1,"sims":[{"cr":"همراه اول","nt":"5G","sg":4,"sl":0,"sv":"in"},{"cr":"Irancell","nt":"LTE","sg":3,"sl":1,"sv":"in"}],"ts":1763800000000,"vpn":false}"#
        )

        let rebootData = try XCTUnwrap(ext.variants["reboot"])
        let reboot = try JSONDecoder().decode(TelemetryDelta.self, from: rebootData)
        let rebootJson = String(data: try reboot.canonicalData(), encoding: .utf8)
        XCTAssertEqual(
            rebootJson,
            #"{"bat":64,"chg":false,"eco":false,"ecoTh":15,"hlp":"dead_after_reboot","hs":false,"seq":2,"sims":[{"cr":"IR-MCI","nt":"LTE","sg":3,"sl":0,"sv":"in"}],"ts":1763800010000,"urg":true,"vpn":false}"#
        )

        let deltaExt = try XCTUnwrap(try ContractFixtures.extensions()[Ext.telemetryDelta])
        let deltaData = try XCTUnwrap(deltaExt.variants["delta"])
        let delta = try JSONDecoder().decode(TelemetryDelta.self, from: deltaData)
        let deltaJson = String(data: try delta.canonicalData(), encoding: .utf8)
        XCTAssertEqual(
            deltaJson,
            #"{"bat":81,"seq":2,"sims":[{"cr":"همراه اول","nt":"5G","sg":2,"sl":0,"sv":"in"},{"cr":"Irancell","nt":"LTE","sg":3,"sl":1,"sv":"in"}],"ts":1763800006000}"#
        )

        // Forward-compatible decoding of unknown fields
        let unknownData = try XCTUnwrap(ext.variants["unknown"])
        let unknown = try JSONDecoder().decode(TelemetryDelta.self, from: unknownData)
        XCTAssertEqual(unknown.bat, 50)
        XCTAssertEqual(unknown.hlp, .stopped)
    }

    func testDeltaMergingStaleDropAndGapRecovery() throws {
        let handler = TelemetryExtension()
        let reg = ExtensionRegistry()
        let port = Port()
        try reg.register(handler)
        reg.start()
        reg.linkUp(port)
        reg.peerCaps(["\(Ext.telemetry)/1"])
        // linkUp requested initial full snapshot
        XCTAssertEqual(port.sent.count, 1)
        XCTAssertEqual(try port.lastHeader().t, Ext.telemetry)

        var updates: [(TelemetryState, Bool)] = []
        handler.onUpdate = { updates.append(($0, $1)) }

        // 1. Full snapshot arrives (seq 1)
        let fullBody = try JSONSerialization.data(withJSONObject: [
            "seq": 1, "ts": 1000, "bat": 80, "chg": false, "hs": true, "hlp": "alive",
        ])
        let fullEnv = env(Ext.telemetry, fullBody, re: try port.lastHeader().id)
        XCTAssertTrue(reg.route(try Control.header(fullEnv), fullEnv))
        XCTAssertEqual(handler.latest?.bat, 80)
        XCTAssertEqual(handler.latest?.hs, true)

        // 2. Next sequential delta (seq 2) merges cleanly without re-requesting snapshot
        let d2Body = try JSONSerialization.data(withJSONObject: ["seq": 2, "ts": 6000, "bat": 79])
        let d2Env = env(Ext.telemetryDelta, d2Body)
        XCTAssertTrue(reg.route(try Control.header(d2Env), d2Env))
        XCTAssertEqual(handler.latest?.bat, 79)
        XCTAssertEqual(handler.latest?.hs, true)
        XCTAssertEqual(port.sent.count, 1)

        // 3. Stale/duplicate delta (seq <= lastSeq) is dropped
        let staleBody = try JSONSerialization.data(withJSONObject: ["seq": 2, "ts": 6001, "bat": 10])
        let staleEnv = env(Ext.telemetryDelta, staleBody)
        XCTAssertTrue(reg.route(try Control.header(staleEnv), staleEnv))
        XCTAssertEqual(handler.latest?.bat, 79)

        // 4. Sequence gap (seq 5 skips 3..4) merges known fields and requests fresh full snapshot
        let gapBody = try JSONSerialization.data(withJSONObject: ["seq": 5, "ts": 9000, "hlp": "dead_after_reboot", "urg": true])
        let gapEnv = env(Ext.telemetryDelta, gapBody)
        XCTAssertTrue(reg.route(try Control.header(gapEnv), gapEnv))
        XCTAssertEqual(handler.latest?.hlp, .deadAfterReboot)
        XCTAssertEqual(updates.last?.1, true)
        XCTAssertEqual(port.sent.count, 2, "seq gap should trigger recovery snapshot request")
    }

    func testMalformedAndTruncatedPayloadsNeverCrashOrDisableExtension() throws {
        let handler = TelemetryExtension()
        let reg = ExtensionRegistry()
        let port = Port()
        try reg.register(handler)
        reg.start()
        reg.linkUp(port)
        reg.peerCaps(["\(Ext.telemetry)/1"])

        let malformedBodies = [
            Data(),
            Data("{\"seq\":0,\"ts\":1}".utf8),
            Data("{\"seq\":1,\"ts\":\"bad\"}".utf8),
            Data("{\"seq\":2,\"ts\":1000,\"bat\":\"99\",\"sims\":[{\"sl\":99,\"sg\":9,\"cr\":1}]}".utf8),
        ]
        for b in malformedBodies {
            let e = Data("{\"t\":\"\(Ext.telemetryDelta)\",\"b\":".utf8) + (b.isEmpty ? Data("{}".utf8) : b) + Data("}".utf8)
            XCTAssertTrue(reg.route(try Control.header(e), e))
        }
        // Verify valid telemetry still works after 15 bad bodies (malformed inputs must not trip maxFailures)
        for i in 0..<15 {
            let e = env(Ext.telemetryDelta, Data("{\"seq\":-1,\"ts\":\(i)}".utf8))
            XCTAssertTrue(reg.route(try Control.header(e), e))
        }
        XCTAssertEqual(reg.caps, ["\(Ext.telemetry)/1"], "malformed inputs must not trip maxFailures")

        let good = env(Ext.telemetry, Data("{\"seq\":10,\"ts\":5000,\"bat\":55}".utf8))
        XCTAssertTrue(reg.route(try Control.header(good), good))
        XCTAssertEqual(handler.latest?.bat, 55)
    }

    func testSimServiceNormalizationAndHasServiceParity() throws {
        let first = Data("""
        {"seq":1,"ts":1000,"sims":[
          {"sl":0,"sg":3,"cr":"A","sv":"in"},
          {"sl":1,"sg":2,"cr":"B","sv":"out"},
          {"sl":2,"sg":2,"cr":"C","sv":"none"},
          {"sl":3,"sg":1,"cr":"D","sv":"emergency"}
        ]}
        """.utf8)
        XCTAssertEqual(try XCTUnwrap(JSONDecoder().decode(TelemetryDelta.self, from: first).sims).map(\.sv), ["in", "out", "out", "emergency"])

        let second = Data("""
        {"seq":2,"ts":1001,"sims":[
          {"sl":0,"sg":0,"cr":"E","sv":"off"},
          {"sl":1,"sg":4,"cr":"F","sv":"bogus"}
        ]}
        """.utf8)
        XCTAssertEqual(try XCTUnwrap(JSONDecoder().decode(TelemetryDelta.self, from: second).sims).map(\.sv), ["off", nil])

        XCTAssertTrue(SimInfo(slot: 0, sub: 1, name: "S1", carrier: "A", signal: 3, service: "in").hasService)
        for state in ["out", "none", "emergency", "off"] {
            XCTAssertFalse(SimInfo(slot: 0, sub: 1, name: "S1", carrier: "A", signal: 3, service: state).hasService, "expected no service for \(state)")
        }
    }
}
