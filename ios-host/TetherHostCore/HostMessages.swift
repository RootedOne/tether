import Foundation

/// Control message envelope header (protocol §5).
public struct HostMessageHeader: Codable, Equatable {
    public var t: String
    public var id: Int?
    public var re: Int?

    public init(t: String, id: Int? = nil, re: Int? = nil) {
        self.t = t
        self.id = id
        self.re = re
    }
}

public struct HostEmpty: Codable, Equatable {
    public init() {}
}

public enum HostControl {
    private static let decoderKey = "app.tether.host.json.decoder"

    private static func threadDecoder() -> JSONDecoder {
        let dict = Thread.current.threadDictionary
        if let cached = dict[decoderKey] as? JSONDecoder {
            return cached
        }
        let dec = JSONDecoder()
        dict[decoderKey] = dec
        return dec
    }

    private struct Out<B: Encodable>: Encodable {
        let t: String
        let id: Int?
        let re: Int?
        let b: B
    }

    private struct BodyOnly<B: Decodable>: Decodable {
        let b: B
    }

    public static func encode<B: Encodable>(_ type: String, _ body: B, id: Int? = nil, re: Int? = nil) throws -> Data {
        try HostJSON.encode(Out(t: type, id: id, re: re, b: body))
    }

    public static func header(_ data: Data) throws -> HostMessageHeader {
        try threadDecoder().decode(HostMessageHeader.self, from: data)
    }

    public static func body<B: Decodable>(_ type: B.Type, from data: Data) throws -> B {
        try threadDecoder().decode(BodyOnly<B>.self, from: data).b
    }
}

public enum HostMsgType {
    public static let ping = "ping", pong = "pong", status = "status", sync = "sync"
    public static let smsBatch = "sms.batch", smsNew = "sms.new", smsSend = "sms.send", smsRead = "sms.read", smsUnread = "sms.unread", smsResult = "sms.result"
    public static let contactsBatch = "contacts.batch", contactAdd = "contact.add", contactUpdate = "contact.update", contactStar = "contact.star", contactResult = "contact.result"
    public static let contactSave = "contact.save", contactDelete = "contact.delete"
    public static let callsBatch = "calls.batch", callState = "call.state", callList = "call.list"
    public static let callAnswer = "call.answer", callReject = "call.reject", callEnd = "call.end"
    public static let callHold = "call.hold", callMute = "call.mute", callDtmf = "call.dtmf"
    public static let callDial = "call.dial", callDialed = "call.dialed", callTake = "call.take"
    public static let audioStart = "audio.start", audioStop = "audio.stop", audioStats = "audio.stats", audioSet = "audio.set", audioUplink = "audio.uplink"
    public static let selftest = "selftest", selftestResult = "selftest.result"
    public static let netGet = "net.get", netSet = "net.set", netState = "net.state"
    public static let smsDelete = "sms.delete", smsDeleted = "sms.deleted", callsDelete = "calls.delete", callsDeleted = "calls.deleted"
    public static let listsSet = "lists.set", lists = "lists", syncIds = "sync.ids"
    public static let ussdSend = "ussd.send", ussdAlias = "ussd", ussdResult = "ussd.result", ussdReply = "ussd.reply", ussdCancel = "ussd.cancel"
    public static let phoneFind = "phone.find", phoneFinding = "phone.finding", ringerSet = "ringer.set", ringerResult = "ringer.result"
    public static let smsSchedule = "sms.schedule", smsUnschedule = "sms.unschedule", smsScheduled = "sms.scheduled"
    public static let unpair = "unpair", error = "error"

    // Built-in extensions (§7)
    public static let extEcho = "x.tether.echo"
    public static let extTelemetry = "x.tether.telemetry"
    public static let extTelemetryDelta = "x.tether.telemetry.delta"
    public static let extLan = "x.tether.lan"
}

// MARK: - Core Protocol Objects (iOS 12 safe, no Identifiable)

public struct HostSms: Codable, Equatable, Hashable {
    public var id: Int64
    public var thread: Int64
    public var addr: String
    public var body: String
    public var date: Int64
    public var box: Int
    public var read: Bool
    public var sub: Int?

    public init(id: Int64, thread: Int64, addr: String, body: String, date: Int64, box: Int, read: Bool, sub: Int? = nil) {
        self.id = id; self.thread = thread; self.addr = addr; self.body = body
        self.date = date; self.box = box; self.read = read; self.sub = sub
    }
}

public struct HostPhone: Codable, Equatable, Hashable {
    public var n: String
    public var type: String
    public var label: String?

    public init(n: String, type: String = "mobile", label: String? = nil) {
        self.n = n; self.type = type; self.label = label
    }
}

public struct HostContact: Codable, Equatable, Hashable {
    public var id: Int64
    public var name: String
    public var phones: [HostPhone]
    public var emails: [String]
    public var photo: String?
    public var starred: Bool

    public init(id: Int64, name: String, phones: [HostPhone], emails: [String] = [], photo: String? = nil, starred: Bool = false) {
        self.id = id; self.name = name; self.phones = phones; self.emails = emails
        self.photo = photo; self.starred = starred
    }
}

public struct HostCallEntry: Codable, Equatable, Hashable {
    public var id: Int64
    public var num: String
    public var name: String?
    public var date: Int64
    public var dur: Int
    public var type: Int
    public var sub: Int?

    public init(id: Int64, num: String, name: String? = nil, date: Int64, dur: Int, type: Int, sub: Int? = nil) {
        self.id = id; self.num = num; self.name = name; self.date = date
        self.dur = dur; self.type = type; self.sub = sub
    }
}

public struct HostCallInfo: Codable, Equatable, Hashable {
    public var cid: String
    public var num: String
    public var name: String?
    public var state: String
    public var dir: String
    public var sub: Int?
    public var since: Int64?
    public var cause: String?
    public var hold: Bool
    public var elsewhere: Bool?
    public var at: String?
    public var tone: String?
    public var alerting: Bool?

    enum CodingKeys: String, CodingKey {
        case cid, num, name, state, dir, sub, since, cause, hold, elsewhere, tone, alerting
        case at = "where"
    }

    public init(cid: String, num: String, name: String? = nil, state: String, dir: String,
                sub: Int? = nil, since: Int64? = nil, cause: String? = nil, hold: Bool = false,
                elsewhere: Bool? = nil, at: String? = nil, tone: String? = nil, alerting: Bool? = nil) {
        self.cid = cid; self.num = num; self.name = name; self.state = state; self.dir = dir
        self.sub = sub; self.since = since; self.cause = cause; self.hold = hold
        self.elsewhere = elsewhere; self.at = at; self.tone = tone; self.alerting = alerting
    }
}

public struct HostSimInfo: Codable, Equatable, Hashable {
    public var slot: Int
    public var sub: Int
    public var name: String
    public var carrier: String
    public var number: String?
    public var signal: Int
    public var net: String?
    public var service: String?
    public var roaming: Bool?
    public var country: String?

    public init(slot: Int, sub: Int, name: String, carrier: String, number: String? = nil, signal: Int = 0,
                net: String? = nil, service: String? = nil, roaming: Bool? = nil, country: String? = nil) {
        self.slot = slot; self.sub = sub; self.name = name; self.carrier = carrier
        self.number = number; self.signal = signal; self.net = net; self.service = service
        self.roaming = roaming; self.country = country
    }
}

public struct HostHelperInfo: Codable, Equatable {
    public var state: String
    public var method: String?
    public var capture: String?
    public var up: Bool
    public var down: Bool
    public var audio: String?

    public init(state: String = "running", method: String? = "ios-voip", capture: String? = "ios-voip",
                up: Bool = true, down: Bool = true, audio: String? = "fallback") {
        self.state = state; self.method = method; self.capture = capture
        self.up = up; self.down = down; self.audio = audio
    }
}

public struct HostClientInfo: Codable, Equatable, Hashable {
    public var name: String
    public var kind: String
    public var `self`: Bool?
    public var audio: Bool?

    public init(name: String, kind: String, isSelf: Bool? = nil, audio: Bool? = nil) {
        self.name = name; self.kind = kind; self.`self` = isSelf; self.audio = audio
    }
}

public struct HostPhoneTools: Codable, Equatable {
    public var ussd: Bool?
    public var find: Bool?
    public var ringer: Bool?
    public var schedule: Bool?

    public init(ussd: Bool? = true, find: Bool? = true, ringer: Bool? = false, schedule: Bool? = true) {
        self.ussd = ussd; self.find = find; self.ringer = ringer; self.schedule = schedule
    }
}

public struct HostStatusBody: Codable, Equatable {
    public var device: String
    public var battery: Int
    public var charging: Bool
    public var sims: [HostSimInfo]
    public var defaultSub: Int?
    public var dialer: Bool
    public var helper: HostHelperInfo
    public var wifi: Bool
    public var adbWifi: Bool
    public var clients: [HostClientInfo]?
    public var tools: HostPhoneTools?
    public var caps: [String]?

    public init(device: String, battery: Int, charging: Bool, sims: [HostSimInfo], defaultSub: Int?,
                dialer: Bool, helper: HostHelperInfo, wifi: Bool, adbWifi: Bool,
                clients: [HostClientInfo]? = nil, tools: HostPhoneTools? = nil, caps: [String]? = nil) {
        self.device = device; self.battery = battery; self.charging = charging; self.sims = sims
        self.defaultSub = defaultSub; self.dialer = dialer; self.helper = helper
        self.wifi = wifi; self.adbWifi = adbWifi; self.clients = clients
        self.tools = tools; self.caps = caps
    }
}

// MARK: - Request / Reply Bodies

public struct HostPingBody: Codable, Equatable {
    public var ts: Int64
    public init(ts: Int64) { self.ts = ts }
}

public struct HostClientHello: Codable, Equatable {
    public var kind: String
    public var name: String
    public init(kind: String, name: String) { self.kind = kind; self.name = name }
}

public struct HostSyncBody: Codable, Equatable {
    public var sms: Int64
    public var calls: Int64
    public var contacts: String
    public var codecs: [String]?
    public var client: HostClientHello?
    public var caps: [String]?

    public init(sms: Int64 = 0, calls: Int64 = 0, contacts: String = "",
                codecs: [String]? = nil, client: HostClientHello? = nil, caps: [String]? = nil) {
        self.sms = sms; self.calls = calls; self.contacts = contacts
        self.codecs = codecs; self.client = client; self.caps = caps
    }
}

public struct HostSmsBatch: Codable, Equatable {
    public var items: [HostSms]
    public var more: Bool
    public init(items: [HostSms], more: Bool) { self.items = items; self.more = more }
}

public struct HostSmsNew: Codable, Equatable {
    public var item: HostSms
    public init(item: HostSms) { self.item = item }
}

public struct HostSmsSend: Codable, Equatable {
    public var to: String
    public var body: String
    public var sub: Int?
    public init(to: String, body: String, sub: Int? = nil) { self.to = to; self.body = body; self.sub = sub }
}

public struct HostSmsResult: Codable, Equatable {
    public var ok: Bool
    public var state: String
    public var err: String?
    public init(ok: Bool, state: String, err: String? = nil) { self.ok = ok; self.state = state; self.err = err }
}

public struct HostSmsRead: Codable, Equatable {
    public var thread: Int64
    public var upTo: Int64
    public init(thread: Int64, upTo: Int64) { self.thread = thread; self.upTo = upTo }
}

public struct HostSmsUnread: Codable, Equatable {
    public var ids: [Int64]
    public var all: Bool?
    public init(ids: [Int64], all: Bool? = true) { self.ids = ids; self.all = all }
}

public struct HostSmsDelete: Codable, Equatable {
    public var ids: [Int64]?
    public var thread: Int64?
    public init(ids: [Int64]? = nil, thread: Int64? = nil) { self.ids = ids; self.thread = thread }
}

public struct HostSmsDeleted: Codable, Equatable {
    public var ok: Bool
    public var ids: [Int64]
    public var thread: Int64?
    public var err: String?
    public init(ok: Bool, ids: [Int64], thread: Int64? = nil, err: String? = nil) {
        self.ok = ok; self.ids = ids; self.thread = thread; self.err = err
    }
}

public struct HostSmsSchedule: Codable, Equatable {
    public var id: String
    public var to: String
    public var body: String
    public var at: Int64
    public var sub: Int?
    public init(id: String, to: String, body: String, at: Int64, sub: Int? = nil) {
        self.id = id; self.to = to; self.body = body; self.at = at; self.sub = sub
    }
}

public struct HostSmsUnschedule: Codable, Equatable {
    public var id: String
    public init(id: String) { self.id = id }
}

public struct HostSmsScheduled: Codable, Equatable {
    public struct Item: Codable, Equatable {
        public var id: String
        public var to: String
        public var body: String
        public var at: Int64
        public var sub: Int?
        public var err: String?
        public init(id: String, to: String, body: String, at: Int64, sub: Int? = nil, err: String? = nil) {
            self.id = id; self.to = to; self.body = body; self.at = at; self.sub = sub; self.err = err
        }
    }
    public var items: [Item]
    public var err: String?
    public init(items: [Item], err: String? = nil) { self.items = items; self.err = err }
}

public struct HostContactsBatch: Codable, Equatable {
    public var items: [HostContact]
    public var more: Bool
    public var version: String
    public var full: Bool
    public init(items: [HostContact], more: Bool, version: String, full: Bool) {
        self.items = items; self.more = more; self.version = version; self.full = full
    }
}

public struct HostContactAdd: Codable, Equatable {
    public var id: Int64?
    public var name: String
    public var phones: [HostPhone]
    public var emails: [String]?
    public init(id: Int64? = nil, name: String, phones: [HostPhone], emails: [String]? = nil) {
        self.id = id; self.name = name; self.phones = phones; self.emails = emails
    }
}

public struct HostContactStar: Codable, Equatable {
    public var id: Int64
    public var on: Bool
    public init(id: Int64, on: Bool) { self.id = id; self.on = on }
}

public struct HostContactDelete: Codable, Equatable {
    public var id: Int64
    public init(id: Int64) { self.id = id }
}

public struct HostContactResult: Codable, Equatable {
    public var ok: Bool
    public var id: Int64?
    public var err: String?
    public init(ok: Bool, id: Int64? = nil, err: String? = nil) { self.ok = ok; self.id = id; self.err = err }
}

public struct HostCallsBatch: Codable, Equatable {
    public var items: [HostCallEntry]
    public var more: Bool
    public init(items: [HostCallEntry], more: Bool) { self.items = items; self.more = more }
}

public struct HostCallsDelete: Codable, Equatable {
    public var ids: [Int64]?
    public var all: Bool?
    public init(ids: [Int64]? = nil, all: Bool? = nil) { self.ids = ids; self.all = all }
}

public struct HostCallsDeleted: Codable, Equatable {
    public var ok: Bool
    public var ids: [Int64]
    public var all: Bool?
    public var err: String?
    public init(ok: Bool, ids: [Int64], all: Bool? = nil, err: String? = nil) {
        self.ok = ok; self.ids = ids; self.all = all; self.err = err
    }
}

public struct HostCallList: Codable, Equatable {
    public var calls: [HostCallInfo]
    public init(calls: [HostCallInfo]) { self.calls = calls }
}

public struct HostCallRef: Codable, Equatable {
    public var cid: String
    public init(cid: String) { self.cid = cid }
}

public struct HostCallHold: Codable, Equatable {
    public var cid: String
    public var on: Bool
    public init(cid: String, on: Bool) { self.cid = cid; self.on = on }
}

public struct HostCallMute: Codable, Equatable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}

public struct HostCallDtmf: Codable, Equatable {
    public var cid: String
    public var d: String
    public init(cid: String, d: String) { self.cid = cid; self.d = d }
}

public struct HostCallDial: Codable, Equatable {
    public var num: String
    public var sub: Int?
    public init(num: String, sub: Int? = nil) { self.num = num; self.sub = sub }
}

public struct HostOkResult: Codable, Equatable {
    public var ok: Bool
    public var err: String?
    public init(ok: Bool, err: String? = nil) { self.ok = ok; self.err = err }
}

public struct HostAudioStart: Codable, Equatable {
    public var codec: String
    public var rate: Int
    public var ms: Int
    public var up: Bool
    public var bitrate: Int?
    public init(codec: String, rate: Int, ms: Int, up: Bool, bitrate: Int? = nil) {
        self.codec = codec; self.rate = rate; self.ms = ms; self.up = up; self.bitrate = bitrate
    }
}

public struct HostListsSet: Codable, Equatable {
    public var what: String
    public var num: String?
    public var thread: Int64?
    public var on: Bool
    public init(what: String, num: String? = nil, thread: Int64? = nil, on: Bool) {
        self.what = what; self.num = num; self.thread = thread; self.on = on
    }
}

public struct HostBlockLists: Codable, Equatable {
    public var blocked: [String]
    public var muted: [Int64]
    public var system: Bool?
    public var err: String?
    public init(blocked: [String] = [], muted: [Int64] = [], system: Bool? = false, err: String? = nil) {
        self.blocked = blocked; self.muted = muted; self.system = system; self.err = err
    }
}

public struct HostSyncIds: Codable, Equatable {
    public var sms: [[Int64]]
    public var calls: [[Int64]]
    public var more: Bool?
    public init(sms: [[Int64]], calls: [[Int64]], more: Bool? = nil) {
        self.sms = sms; self.calls = calls; self.more = more
    }
}

public struct HostUssdSend: Codable, Equatable {
    public var code: String
    public var sub: Int?
    public init(code: String, sub: Int? = nil) { self.code = code; self.sub = sub }
}

public struct HostUssdResult: Codable, Equatable {
    public var ok: Bool
    public var text: String?
    public var err: String?
    public var session: Bool?
    public init(ok: Bool, text: String? = nil, err: String? = nil, session: Bool? = nil) {
        self.ok = ok; self.text = text; self.err = err; self.session = session
    }
}

public enum HostUssdCode {
    public static func isValid(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard (3...32).contains(u.count), u.first == 0x2A || u.first == 0x23, u.last == 0x23 else { return false }
        return u.dropFirst().allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2A || $0 == 0x23 }
    }
}

public struct HostPhoneFind: Codable, Equatable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}

public struct HostPhoneFinding: Codable, Equatable {
    public var on: Bool
    public var err: String?
    public init(on: Bool, err: String? = nil) { self.on = on; self.err = err }
}

public struct HostNetState: Codable, Equatable {
    public var data: Bool?
    public var hotspot: Bool?
    public var bt: Bool?
    public var vpn: Bool?
    public var airplane: Bool?
    public var err: String?
    public init(data: Bool? = nil, hotspot: Bool? = nil, bt: Bool? = true, vpn: Bool? = nil, airplane: Bool? = nil, err: String? = nil) {
        self.data = data; self.hotspot = hotspot; self.bt = bt; self.vpn = vpn; self.airplane = airplane; self.err = err
    }
}

public struct HostErrorBody: Codable, Equatable {
    public var msg: String
    public var t: String?
    public var code: String?
    public init(msg: String, t: String? = nil, code: String? = nil) {
        self.msg = msg; self.t = t; self.code = code
    }
}

// MARK: - Extensions (§7.9 Echo, §7.10 Telemetry, LAN)

public struct HostEchoRequest: Codable, Equatable {
    public var ts: Int64?
    public var data: String?
    public init(ts: Int64, data: String? = nil) { self.ts = ts; self.data = data }
}

public struct HostEchoReply: Codable, Equatable {
    public var ts: Int64
    public var data: String?
    public var at: Int64
    public var via: String
    public init(ts: Int64, data: String? = nil, at: Int64, via: String) {
        self.ts = ts; self.data = data; self.at = at; self.via = via
    }
}

public struct HostLanOffer: Codable, Equatable {
    public var addrs: [String]
    public var port: Int
    public var ticketId: String
    public var secret: String
    public var ttlMs: Int

    public init(addrs: [String], port: Int, ticketId: String, secret: String, ttlMs: Int) {
        self.addrs = addrs; self.port = port; self.ticketId = ticketId
        self.secret = secret; self.ttlMs = ttlMs
    }
}

// MARK: - Audio Channel (0x01)

public struct HostAudioFrame: Equatable {
    public enum Codec: UInt8 { case opus = 1, pcmu = 2 }
    public var codec: Codec
    public var seq: UInt16
    public var payload: Data

    public init(codec: Codec, seq: UInt16, payload: Data) {
        self.codec = codec; self.seq = seq; self.payload = payload
    }

    public func encoded() -> Data {
        var d = Data([codec.rawValue])
        d.appendBE(seq)
        d.append(payload)
        return d
    }

    public static func parse(_ d: Data) -> HostAudioFrame? {
        guard d.count >= 3, let c = Codec(rawValue: d[d.startIndex]) else { return nil }
        return HostAudioFrame(codec: c, seq: d.readBE16(at: 1), payload: Data(d.dropFirst(3)))
    }
}

// MARK: - Schedule Validator

public enum HostScheduleValidator {
    public static let minLeadSeconds: TimeInterval = 60
    public static let maxLeadSeconds: TimeInterval = 400 * 24 * 3600
    public static let maxBodyLength: Int = 5_000
    public static let maxPending: Int = 50

    public enum Problem: Equatable {
        case invalidId
        case emptyRecipient
        case emptyBody
        case bodyTooLong
        case inPast
        case tooFar
        case queueFull
    }

    public static func validate(id: String = "id",
                                to: String,
                                body: String,
                                at: Date,
                                now: Date = Date(),
                                pendingCount: Int = 0,
                                isReplacement: Bool = false) -> Problem? {
        if id.isEmpty || id.count > 64 { return .invalidId }
        if to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyRecipient }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyBody }
        if body.utf16.count > maxBodyLength { return .bodyTooLong }
        if !isReplacement && pendingCount >= maxPending { return .queueFull }
        let lead = at.timeIntervalSince(now)
        if lead < minLeadSeconds { return .inPast }
        if lead > maxLeadSeconds { return .tooFar }
        return nil
    }
}
