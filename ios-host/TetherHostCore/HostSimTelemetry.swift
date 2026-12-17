import CoreTelephony
import Foundation
import UIKit

/// Helper health states for `x.tether.telemetry` (§7.10).
public enum HostHelperHealthState: String, Codable, Equatable, Hashable {
    case alive
    case deadAfterReboot = "dead_after_reboot"
    case unpaired
    case stopped
}

/// Wire SIM entry inside `x.tether.telemetry` / `x.tether.telemetry.delta`.
public struct HostSimTelemetry: Codable, Equatable, Hashable {
    public var sl: Int
    public var sg: Int
    public var cr: String
    public var nt: String?
    public var sv: String?

    public init(sl: Int, sg: Int, cr: String, nt: String? = nil, sv: String? = nil) {
        self.sl = sl
        let normalizedSv = Self.normalizeService(sv)
        self.sv = normalizedSv
        let clampedSg = max(-1, min(4, sg))
        if let s = normalizedSv, s != "in" {
            self.sg = 0
        } else {
            self.sg = clampedSg
        }
        self.cr = cr
        self.nt = (nt?.isEmpty == false) ? nt : nil
    }

    public static func normalizeService(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        switch raw {
        case "none", "out": return "out"
        case "in", "emergency", "off": return raw
        default: return nil
        }
    }
}

/// Full telemetry state (`x.tether.telemetry`).
public struct HostTelemetryState: Codable, Equatable, Hashable {
    public var sims: [HostSimTelemetry]?
    public var bat: Int?
    public var chg: Bool?
    public var hs: Bool?
    public var vpn: Bool?
    public var hlp: HostHelperHealthState?
    public var eco: Bool?
    public var ecoTh: Int?

    public init(sims: [HostSimTelemetry]? = nil, bat: Int? = nil, chg: Bool? = nil, hs: Bool? = nil,
                vpn: Bool? = nil, hlp: HostHelperHealthState? = nil, eco: Bool? = nil, ecoTh: Int? = nil) {
        self.sims = sims
        self.bat = bat.map { max(0, min(100, $0)) }
        self.chg = chg
        self.hs = hs
        self.vpn = vpn
        self.hlp = hlp
        self.eco = eco
        self.ecoTh = ecoTh.map { max(5, min(50, $0)) }
    }

    public func applying(_ delta: HostTelemetryDelta) -> HostTelemetryState {
        HostTelemetryState(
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

    public func diff(from previous: HostTelemetryState?, seq: Int, ts: Int64, urgent: Bool = false) -> HostTelemetryDelta? {
        guard let previous = previous else {
            return HostTelemetryDelta(seq: seq, ts: ts, sims: sims, bat: bat, chg: chg, hs: hs,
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
        return HostTelemetryDelta(seq: seq, ts: ts, sims: dSims, bat: dBat, chg: dChg, hs: dHs,
                                  vpn: dVpn, hlp: dHlp, eco: dEco, ecoTh: dEcoTh, urg: urgent ? true : nil)
    }
}

/// Wire body for `x.tether.telemetry` and `x.tether.telemetry.delta`.
public struct HostTelemetryDelta: Codable, Equatable, Hashable {
    public var seq: Int
    public var ts: Int64
    public var sims: [HostSimTelemetry]?
    public var bat: Int?
    public var chg: Bool?
    public var hs: Bool?
    public var vpn: Bool?
    public var hlp: HostHelperHealthState?
    public var eco: Bool?
    public var ecoTh: Int?
    public var urg: Bool?

    public init(seq: Int, ts: Int64, sims: [HostSimTelemetry]? = nil, bat: Int? = nil, chg: Bool? = nil,
                hs: Bool? = nil, vpn: Bool? = nil, hlp: HostHelperHealthState? = nil, eco: Bool? = nil,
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

    private enum CodingKeys: String, CodingKey {
        case seq, ts, sims, bat, chg, hs, vpn, hlp, eco, ecoTh, urg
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
            sims = rawSims.compactMap { $0.sim }
        } else {
            sims = nil
        }
        if let rawBat = try? c.decodeIfPresent(Int.self, forKey: .bat) {
            bat = max(0, min(100, rawBat))
        } else {
            bat = nil
        }
        chg = try? c.decodeIfPresent(Bool.self, forKey: .chg)
        hs = try? c.decodeIfPresent(Bool.self, forKey: .hs)
        vpn = try? c.decodeIfPresent(Bool.self, forKey: .vpn)
        hlp = try? c.decodeIfPresent(HostHelperHealthState.self, forKey: .hlp)
        eco = try? c.decodeIfPresent(Bool.self, forKey: .eco)
        if let rawEcoTh = try? c.decodeIfPresent(Int.self, forKey: .ecoTh) {
            ecoTh = max(5, min(50, rawEcoTh))
        } else {
            ecoTh = nil
        }
        urg = ((try? c.decodeIfPresent(Bool.self, forKey: .urg)) == true) ? true : nil
    }

    private struct LossySim: Decodable {
        let sim: HostSimTelemetry?
        enum SimKeys: String, CodingKey { case sl, sg, cr, nt, sv }
        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: SimKeys.self)
            guard let c = c,
                  let sl = try? c.decode(Int.self, forKey: .sl), (0...3).contains(sl),
                  let sg = try? c.decode(Int.self, forKey: .sg), (-1...10).contains(sg),
                  let cr = try? c.decode(String.self, forKey: .cr) else {
                sim = nil
                return
            }
            let nt = try? c.decodeIfPresent(String.self, forKey: .nt)
            let rawSv = try? c.decodeIfPresent(String.self, forKey: .sv)
            sim = HostSimTelemetry(sl: sl, sg: sg, cr: cr, nt: nt, sv: rawSv)
        }
    }

    public func canonicalData() throws -> Data {
        try HostJSON.encode(self)
    }

    public var asState: HostTelemetryState {
        HostTelemetryState(sims: sims, bat: bat, chg: chg, hs: hs, vpn: vpn, hlp: hlp, eco: eco, ecoTh: ecoTh)
    }
}

/// CoreTelephony + UIDevice + BSD interface enumerator (iOS 12.0 through iOS 27.x).
public final class SimEnumerator {
    public struct UserSimProfile: Codable, Equatable {
        public var slot: Int
        public var carrier: String
        public var number: String?
        public var country: String?

        public init(slot: Int, carrier: String, number: String? = nil, country: String? = nil) {
            self.slot = slot; self.carrier = carrier; self.number = number; self.country = country
        }
    }

    private let networkInfo = CTTelephonyNetworkInfo()
    public var profiles: [Int: UserSimProfile] = [:]

    public init(profiles: [Int: UserSimProfile] = [:]) {
        self.profiles = profiles
    }

    /// Maps CoreTelephony radio access technology constants (or symbolic names) to protocol `net` strings.
    public static func mapRadioTechnology(_ tech: String?) -> String? {
        guard let tech = tech, !tech.isEmpty else { return nil }
        if #available(iOS 14.1, *) {
            if tech == CTRadioAccessTechnologyNRNSA || tech == CTRadioAccessTechnologyNR {
                return "5G"
            }
        }
        switch tech {
        case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyCDMA1x, "GPRS", "CDMA1x":
            return "2G"
        case CTRadioAccessTechnologyEdge, "Edge", "EDGE":
            return "E"
        case CTRadioAccessTechnologyWCDMA, CTRadioAccessTechnologyHSDPA, CTRadioAccessTechnologyHSUPA,
             CTRadioAccessTechnologyCDMAEVDORev0, CTRadioAccessTechnologyCDMAEVDORevA,
             CTRadioAccessTechnologyCDMAEVDORevB, CTRadioAccessTechnologyeHRPD,
             "WCDMA", "HSDPA", "HSUPA", "3G":
            return "3G"
        case CTRadioAccessTechnologyLTE, "LTE":
            return "LTE"
        case "CTRadioAccessTechnologyNRNSA", "CTRadioAccessTechnologyNR", "NRNSA", "NR", "5G":
            return "5G"
        default:
            return nil
        }
    }

    /// Resolves a carrier display name, falling back to user SIM 1/2 profile when iOS 16.4+ returns `"--"` or empty.
    public static func resolveCarrierName(raw: String?, slot: Int, profiles: [Int: UserSimProfile]) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty && trimmed != "--" && trimmed != "Carrier" {
            return trimmed
        }
        if let custom = profiles[slot]?.carrier.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return "SIM \(slot + 1)"
    }

    public func currentSims() -> [HostSimInfo] {
        let radios = networkInfo.serviceCurrentRadioAccessTechnology ?? [:]
        let providers = networkInfo.serviceSubscriberCellularProviders ?? [:]
        let serviceIds = Array(Set(Array(radios.keys) + Array(providers.keys))).sorted()

        if serviceIds.isEmpty {
            if !profiles.isEmpty {
                return profiles.keys.sorted().compactMap { slot in
                    guard let p = profiles[slot] else { return nil }
                    return HostSimInfo(slot: slot, sub: slot + 1, name: p.carrier, carrier: p.carrier,
                                       number: p.number, signal: 0, net: nil, service: "none",
                                       roaming: false, country: p.country)
                }
            }
            return [HostSimInfo(slot: 0, sub: 1, name: "SIM 1", carrier: "SIM 1",
                                number: nil, signal: 0, net: nil, service: "none",
                                roaming: false, country: nil)]
        }

        var result: [HostSimInfo] = []
        for (idx, sid) in serviceIds.enumerated() {
            let carrierObj = providers[sid]
            let net = Self.mapRadioTechnology(radios[sid])
            let carrierName = Self.resolveCarrierName(raw: carrierObj?.carrierName, slot: idx, profiles: profiles)
            let hasRadio = (net != nil)
            let service = hasRadio ? "in" : "none"
            let signal = hasRadio ? 3 : 0
            let country = carrierObj?.isoCountryCode?.lowercased() ?? profiles[idx]?.country?.lowercased()
            let cleanCountry = (country == "--" || country?.isEmpty == true) ? nil : country
            result.append(HostSimInfo(
                slot: idx,
                sub: idx + 1,
                name: carrierName,
                carrier: carrierName,
                number: profiles[idx]?.number,
                signal: signal,
                net: net,
                service: service,
                roaming: false,
                country: cleanCountry
            ))
        }
        return result
    }

    public func currentBattery() -> (level: Int, charging: Bool) {
        let dev = UIDevice.current
        if !dev.isBatteryMonitoringEnabled {
            dev.isBatteryMonitoringEnabled = true
        }
        let raw = dev.batteryLevel
        let pct = raw < 0 ? 100 : max(0, min(100, Int((raw * 100.0).rounded())))
        let charging = (dev.batteryState == .charging || dev.batteryState == .full)
        return (pct, charging)
    }

    public func currentNetworkFlags() -> (wifi: Bool, hotspot: Bool, vpn: Bool) {
        var wifi = false
        var hotspot = false
        var vpn = false
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let p = cur {
                let flags = Int32(p.pointee.ifa_flags)
                let up = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                if up, let nameC = p.pointee.ifa_name {
                    let name = String(cString: nameC)
                    if let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                        if name == "en0" { wifi = true }
                        if name.hasPrefix("bridge") || name.hasPrefix("ap") { hotspot = true }
                        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") { vpn = true }
                    }
                }
                cur = p.pointee.ifa_next
            }
        }
        return (wifi, hotspot, vpn)
    }

    public func snapshotState(eco: Bool = false, ecoTh: Int = 15) -> HostTelemetryState {
        let sims = currentSims().map { s in
            HostSimTelemetry(sl: s.slot, sg: s.signal, cr: s.carrier, nt: s.net, sv: s.service)
        }
        let bat = currentBattery()
        let net = currentNetworkFlags()
        return HostTelemetryState(
            sims: sims,
            bat: bat.level,
            chg: bat.charging,
            hs: net.hotspot,
            vpn: net.vpn,
            hlp: .alive,
            eco: eco,
            ecoTh: ecoTh
        )
    }
}

/// Stateful telemetry emitter implementing 5 s debounce throttle, urgent bypass, and delta encoding (§7.10).
public final class HostTelemetryEngine {
    public let minIntervalSeconds: TimeInterval
    private var lastSentState: HostTelemetryState?
    private var lastSentAt: Date?
    private var seq: Int = 0
    private let lock = NSLock()

    public init(minIntervalSeconds: TimeInterval = 5.0) {
        self.minIntervalSeconds = minIntervalSeconds
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        lastSentState = nil
        lastSentAt = nil
        seq = 0
    }

    /// Always produces a full snapshot (`x.tether.telemetry`) for an explicit client request.
    public func fullSnapshot(state: HostTelemetryState, now: Date = Date(), urgent: Bool = false) -> HostTelemetryDelta {
        lock.lock(); defer { lock.unlock() }
        seq += 1
        lastSentState = state
        lastSentAt = now
        let ts = Int64(now.timeIntervalSince1970 * 1000)
        return HostTelemetryDelta(seq: seq, ts: ts, sims: state.sims, bat: state.bat, chg: state.chg,
                                  hs: state.hs, vpn: state.vpn, hlp: state.hlp, eco: state.eco,
                                  ecoTh: state.ecoTh, urg: urgent ? true : nil)
    }

    /// Evaluates whether a new telemetry frame should be emitted.
    /// Returns `(type, delta)` or `nil` if suppressed (unchanged or within 5 s non-urgent debounce).
    public func evaluate(state: HostTelemetryState, now: Date = Date(), urgent: Bool = false) -> (type: String, delta: HostTelemetryDelta)? {
        lock.lock(); defer { lock.unlock() }
        if !urgent, let lastAt = lastSentAt, now.timeIntervalSince(lastAt) < minIntervalSeconds {
            return nil
        }
        let nextSeq = seq + 1
        let ts = Int64(now.timeIntervalSince1970 * 1000)
        let isFirst = (lastSentState == nil)
        guard let delta = state.diff(from: lastSentState, seq: nextSeq, ts: ts, urgent: urgent) else {
            return nil
        }
        seq = nextSeq
        lastSentState = state
        lastSentAt = now
        let msgType = isFirst ? HostMsgType.extTelemetry : HostMsgType.extTelemetryDelta
        return (msgType, delta)
    }
}
