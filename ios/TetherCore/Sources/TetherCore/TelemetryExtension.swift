import Foundation

/// Health state of Android's uid 2000 shell helper reported in `x.tether.telemetry` (§7.10).
public enum HelperHealthState: String, Codable, Equatable, Hashable, Sendable {
    case alive
    case deadAfterReboot = "dead_after_reboot"
    case unpaired
    case stopped
}

/// Radio state for one SIM slot reported inside telemetry.
public struct SimTelemetry: Codable, Equatable, Hashable, Sendable {
    public var sl: Int
    public var sg: Int
    public var cr: String
    public var nt: String?
    public var sv: String?

    public init(sl: Int, sg: Int, cr: String, nt: String? = nil, sv: String? = nil) {
        self.sl = sl
        self.sg = max(-1, min(4, sg))
        self.cr = cr
        self.nt = nt?.isEmpty == false ? nt : nil
        self.sv = sv?.isEmpty == false ? sv : nil
    }
}

/// Full telemetry snapshot (`x.tether.telemetry`).
public struct TelemetryState: Codable, Equatable, Hashable, Sendable {
    public var sims: [SimTelemetry]?
    public var bat: Int?
    public var chg: Bool?
    public var hs: Bool?
    public var vpn: Bool?
    public var hlp: HelperHealthState?
    public var eco: Bool?
    public var ecoTh: Int?

    public init(sims: [SimTelemetry]? = nil, bat: Int? = nil, chg: Bool? = nil, hs: Bool? = nil,
                vpn: Bool? = nil, hlp: HelperHealthState? = nil, eco: Bool? = nil, ecoTh: Int? = nil) {
        self.sims = sims
        self.bat = bat.map { max(0, min(100, $0)) }
        self.chg = chg
        self.hs = hs
        self.vpn = vpn
        self.hlp = hlp
        self.eco = eco
        self.ecoTh = ecoTh.map { max(5, min(50, $0)) }
    }

    public func applying(_ delta: TelemetryDelta) -> TelemetryState {
        TelemetryState(
            sims: delta.sims ?? sims,
            bat: delta.bat ?? bat,
            chg: delta.chg ?? chg,
            hs: delta.hs ?? hs,
            vpn: delta.vpn ?? vpn,
            hlp: delta.hlp ?? hlp,
            eco: delta.eco ?? eco,
            ecoTh: delta.ecoTh ?? ecoTh
        )
    }

    public func diff(from previous: TelemetryState?, seq: Int, ts: Int64, urgent: Bool = false) -> TelemetryDelta? {
        guard let previous else {
            return TelemetryDelta(seq: seq, ts: ts, sims: sims, bat: bat, chg: chg, hs: hs,
                                  vpn: vpn, hlp: hlp, eco: eco, ecoTh: ecoTh, urg: urgent ? true : nil)
        }
        let dSims = sims != previous.sims ? sims : nil
        let dBat = bat != previous.bat ? bat : nil
        let dChg = chg != previous.chg ? chg : nil
        let dHs = hs != previous.hs ? hs : nil
        let dVpn = vpn != previous.vpn ? vpn : nil
        let dHlp = hlp != previous.hlp ? hlp : nil
        let dEco = eco != previous.eco ? eco : nil
        let dEcoTh = ecoTh != previous.ecoTh ? ecoTh : nil
        if dSims == nil && dBat == nil && dChg == nil && dHs == nil &&
           dVpn == nil && dHlp == nil && dEco == nil && dEcoTh == nil {
            return nil
        }
        return TelemetryDelta(seq: seq, ts: ts, sims: dSims, bat: dBat, chg: dChg, hs: dHs,
                              vpn: dVpn, hlp: dHlp, eco: dEco, ecoTh: dEcoTh, urg: urgent ? true : nil)
    }

    public func canonicalBodyData(seq: Int, ts: Int64, urgent: Bool = false) throws -> Data {
        try TelemetryDelta(seq: seq, ts: ts, sims: sims, bat: bat, chg: chg, hs: hs,
                           vpn: vpn, hlp: hlp, eco: eco, ecoTh: ecoTh, urg: urgent ? true : nil).canonicalData()
    }
}

/// Wire body for `x.tether.telemetry` / `x.tether.telemetry.delta`.
public struct TelemetryDelta: Codable, Equatable, Hashable, Sendable {
    public var seq: Int
    public var ts: Int64
    public var sims: [SimTelemetry]?
    public var bat: Int?
    public var chg: Bool?
    public var hs: Bool?
    public var vpn: Bool?
    public var hlp: HelperHealthState?
    public var eco: Bool?
    public var ecoTh: Int?
    public var urg: Bool?

    public init(seq: Int, ts: Int64, sims: [SimTelemetry]? = nil, bat: Int? = nil, chg: Bool? = nil,
                hs: Bool? = nil, vpn: Bool? = nil, hlp: HelperHealthState? = nil, eco: Bool? = nil,
                ecoTh: Int? = nil, urg: Bool? = nil) {
        self.seq = seq
        self.ts = ts
        self.sims = sims
        self.bat = bat.map { max(0, min(100, $0)) }
        self.chg = chg
        self.hs = hs
        self.vpn = vpn
        self.hlp = hlp
        self.eco = eco
        self.ecoTh = ecoTh.map { max(5, min(50, $0)) }
        self.urg = urg == true ? true : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let seqVal = try c.decode(Int.self, forKey: .seq)
        guard seqVal >= 1 else {
            throw DecodingError.dataCorruptedError(forKey: .seq, in: c, debugDescription: "seq must be >= 1")
        }
        seq = seqVal
        ts = try c.decode(Int64.self, forKey: .ts)
        if let rawSims = try? c.decodeIfPresent([LossySim].self, forKey: .sims) {
            sims = rawSims.compactMap(\.sim)
        } else {
            sims = nil
        }
        bat = (try? c.decodeIfPresent(Int.self, forKey: .bat))?.clamped(to: 0...100)
        chg = try? c.decodeIfPresent(Bool.self, forKey: .chg)
        hs = try? c.decodeIfPresent(Bool.self, forKey: .hs)
        vpn = try? c.decodeIfPresent(Bool.self, forKey: .vpn)
        hlp = try? c.decodeIfPresent(HelperHealthState.self, forKey: .hlp)
        eco = try? c.decodeIfPresent(Bool.self, forKey: .eco)
        ecoTh = (try? c.decodeIfPresent(Int.self, forKey: .ecoTh))?.clamped(to: 5...50)
        urg = (try? c.decodeIfPresent(Bool.self, forKey: .urg)) == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case seq, ts, sims, bat, chg, hs, vpn, hlp, eco, ecoTh, urg
    }

    private struct LossySim: Decodable {
        let sim: SimTelemetry?
        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: SimKeys.self)
            guard let c,
                  let sl = try? c.decode(Int.self, forKey: .sl), (0...3).contains(sl),
                  let sg = try? c.decode(Int.self, forKey: .sg), (-1...10).contains(sg),
                  let cr = try? c.decode(String.self, forKey: .cr) else {
                sim = nil; return
            }
            let nt = try? c.decodeIfPresent(String.self, forKey: .nt)
            let rawSv = try? c.decodeIfPresent(String.self, forKey: .sv)
            let sv: String?
            switch rawSv {
            case "none", "out": sv = "out"
            case "in", "emergency", "off": sv = rawSv
            default: sv = nil
            }
            sim = SimTelemetry(sl: sl, sg: sg, cr: cr, nt: nt, sv: sv)
        }
        enum SimKeys: String, CodingKey { case sl, sg, cr, nt, sv }
    }

    public func canonicalData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public var asState: TelemetryState {
        TelemetryState(sims: sims, bat: bat, chg: chg, hs: hs, vpn: vpn, hlp: hlp, eco: eco, ecoTh: ecoTh)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

/// Client-side handler for `x.tether.telemetry` (§7.10).
/// Merges incoming snapshots and sparse deltas, drops stale frames, and requests recovery snapshots on `seq` gaps.
public final class TelemetryExtension: TetherExtension {
    public let id = Ext.telemetry
    public let types: Set<String> = [Ext.telemetry, Ext.telemetryDelta]

    public private(set) var latest: TelemetryState?
    public private(set) var lastSeq: Int = 0
    /// Called on snapshot/delta update with `(state, urgent)`.
    public var onUpdate: ((TelemetryState, Bool) -> Void)?

    private var host: ExtensionHost?
    private var requestedSnapshot = false

    public init() {}

    public func start(_ host: ExtensionHost) {
        self.host = host
    }

    public func stop() {
        host = nil
    }

    public func linkChanged(_ session: ExtensionSession, up: Bool) {
        lastSeq = 0
        requestedSnapshot = false
        if up, latest == nil {
            requestedSnapshot = session.request(Ext.telemetry, Empty()) != nil
        }
    }

    public func refresh(_ session: ExtensionSession) -> Int? {
        requestedSnapshot = true
        return session.request(Ext.telemetry, Empty())
    }

    public func received(_ message: ExtensionMessage, on session: ExtensionSession) throws {
        if message.re != nil && message.t == MsgType.error {
            host?.log("telemetry error reply ignored")
            return
        }
        guard let delta = try? message.body(TelemetryDelta.self) else {
            host?.log("telemetry payload ignored: malformed \(message.t)")
            return
        }
        let isFull = message.t == Ext.telemetry
        if !isFull && delta.seq <= lastSeq {
            return
        }
        if isFull && delta.seq < lastSeq && message.re == nil {
            return
        }

        let urgent = delta.urg == true
        let nextState: TelemetryState
        if isFull {
            nextState = delta.asState
            requestedSnapshot = false
        } else if let current = latest, delta.seq == lastSeq + 1 {
            nextState = current.applying(delta)
        } else {
            nextState = (latest ?? TelemetryState()).applying(delta)
            if !requestedSnapshot {
                requestedSnapshot = session.request(Ext.telemetry, Empty()) != nil
            }
        }
        lastSeq = delta.seq
        latest = nextState
        onUpdate?(nextState, urgent)
    }
}
