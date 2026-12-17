import Foundation
import UIKit

/// Delegates platform-specific actions (SMS compose, Contacts, Call audio, Find My Phone) out of TetherHostCore.
public protocol HostPlatformBridge: AnyObject {
    func platformSendSms(to: String, body: String, sub: Int?, completion: @escaping (HostSmsResult) -> Void)
    func platformFetchContacts() -> (items: [HostContact], version: String)?
    func platformAddContact(_ req: HostContactAdd) -> HostContactResult
    func platformUpdateContact(_ req: HostContactAdd) -> HostContactResult
    func platformStarContact(id: Int64, on: Bool) -> HostContactResult
    func platformDeleteContact(id: Int64) -> HostContactResult
    func platformDialCall(num: String, sub: Int?) -> (ok: Bool, call: HostCallInfo?, err: String?)
    func platformAnswerCall(cid: String) -> HostCallInfo?
    func platformRejectCall(cid: String) -> HostCallInfo?
    func platformEndCall(cid: String) -> HostCallInfo?
    func platformHoldCall(cid: String, on: Bool) -> HostCallInfo?
    func platformMuteCall(on: Bool)
    func platformSendDtmf(cid: String, digit: String)
    func platformActiveCalls() -> [HostCallInfo]
    func platformFindPhone(on: Bool) -> HostPhoneFinding
    func platformReceiveUplinkAudio(_ frame: HostAudioFrame)
}

/// Central coordinator for TetherHost: wires BLE peripheral, LAN fast-transfer, SIM telemetry,
/// encrypted store, and all `PROTOCOL.md` v1 control messages.
public final class HostHub {
    public static let advertisedCaps: [String] = [
        "x.tether.echo/1",
        "x.tether.telemetry/1",
        "x.tether.lan/1"
    ]

    public enum ClipboardIngestOutcome: Equatable {
        case ingested(HostSms)
        case duplicate
        case ignored
    }

    public let identity: HostIdentity
    public let store: HostStore
    public let simEnumerator: SimEnumerator
    public let telemetryEngine: HostTelemetryEngine
    public let lanServer: HostLanServer
    public let ble: HostBlePeripheral
    public let deduplicator: HostIngestDeduplicator

    public weak var platform: HostPlatformBridge?
    public var onStateChanged: (() -> Void)?
    public var onIngestedMessage: ((HostSms) -> Void)?
    /// Optional observer invoked on every outbound control push (used by on-device self-tests).
    public var onPushControlObserver: ((_ data: Data, _ priority: HostOutboundQueue.Priority, _ wakeFirst: Bool) -> Void)?

    private let lock = NSLock()
    private var negotiatedCaps: Set<String> = []
    private var activeCentralKey: Data?
    private var activeTransport: String = "none"
    private var activeClientName: String = "Tether Client"
    private var activeClientKind: String = "iphone"
    private var preferredCodec: String = "opus"

    public init(identity: HostIdentity = HostIdentity(),
                store: HostStore = HostStore(),
                simEnumerator: SimEnumerator? = nil,
                telemetryEngine: HostTelemetryEngine = HostTelemetryEngine(),
                lanServer: HostLanServer = HostLanServer(),
                deduplicator: HostIngestDeduplicator = HostIngestDeduplicator()) {
        self.identity = identity
        self.store = store
        self.simEnumerator = simEnumerator ?? SimEnumerator(profiles: store.simProfiles())
        self.telemetryEngine = telemetryEngine
        self.lanServer = lanServer
        self.deduplicator = deduplicator
        self.ble = HostBlePeripheral(identity: identity)
        self.ble.delegate = self

        self.lanServer.onReceiveControl = { [weak self] data in
            guard let self = self else { return }
            self.handleControlMessage(data: data, transport: "lan") { outData, priority, wake in
                if priority == .bulk, self.lanServer.trySendBulk(outData) {
                    return
                }
                self.ble.sendControl(outData, priority: priority, wakeFirst: wake)
            }
        }
    }

    public func currentStatusBody() -> HostStatusBody {
        let bat = simEnumerator.currentBattery()
        let net = simEnumerator.currentNetworkFlags()
        let sims = simEnumerator.currentSims()
        let clients: [HostClientInfo]
        lock.lock()
        let hasClient = (activeCentralKey != nil)
        let cName = activeClientName
        let cKind = activeClientKind
        lock.unlock()
        if hasClient {
            clients = [HostClientInfo(name: cName, kind: cKind, isSelf: true, audio: true)]
        } else {
            clients = []
        }
        return HostStatusBody(
            device: identity.deviceDisplayName,
            battery: bat.level,
            charging: bat.charging,
            sims: sims,
            defaultSub: sims.first?.sub,
            dialer: false,
            helper: HostHelperInfo(state: "running", method: "ios-voip", capture: "ios-voip", up: true, down: true, audio: "fallback"),
            wifi: net.wifi,
            adbWifi: false,
            clients: clients,
            tools: HostPhoneTools(ussd: true, find: true, ringer: false, schedule: true),
            caps: Self.advertisedCaps
        )
    }

    private func emitControl(_ data: Data, priority: HostOutboundQueue.Priority, wakeFirst: Bool = false) {
        onPushControlObserver?(data, priority, wakeFirst)
        if priority == .bulk, lanServer.trySendBulk(data) {
            return
        }
        ble.sendControl(data, priority: priority, wakeFirst: wakeFirst)
    }

    /// Processes an incoming `tetherhost://ingest`, clipboard, or AppIntent message with 60 s FNV-1a deduplication,
    /// persists it, and pushes `sms.new` (urgent+wake), `sms.batch` (bulk via LAN/BLE), and `sms.unread` (bulk via LAN/BLE).
    @discardableResult
    public func ingestExternalMessage(_ payload: HostIngestPayload, now: Date = Date()) -> HostSms? {
        let prefix = payload.isIMessage ? "[iMessage] " : ""
        let attachSuffix = (payload.attachment?.isEmpty == false) ? " [attachment: \(payload.attachment!)]" : ""
        let fullBody = prefix + payload.body + attachSuffix
        guard deduplicator.shouldAccept(sender: payload.from, body: fullBody, now: now) else {
            return nil
        }
        let sms = store.ingestSms(addr: payload.from, body: fullBody, box: 1, date: payload.timestampMs, read: false, sub: payload.sub)
        if let newData = try? HostControl.encode(HostMsgType.smsNew, HostSmsNew(item: sms)) {
            emitControl(newData, priority: .urgent, wakeFirst: true)
        }
        if let batchData = try? HostControl.encode(HostMsgType.smsBatch, HostSmsBatch(items: [sms], more: false)) {
            emitControl(batchData, priority: .bulk, wakeFirst: false)
        }
        if let unreadData = try? HostControl.encode(HostMsgType.smsUnread, HostSmsUnread(ids: store.unreadSmsIds(), all: true)) {
            emitControl(unreadData, priority: .bulk, wakeFirst: false)
        }
        onIngestedMessage?(sms)
        onStateChanged?()
        return sms
    }

    /// Parses clipboard text via `HostClipboardParser` and ingests it with 60 s FNV-1a deduplication.
    @discardableResult
    public func ingestClipboardText(_ rawText: String,
                                    fallbackSender: String = "Clipboard",
                                    now: Date = Date()) -> (outcome: ClipboardIngestOutcome, hasMarker: Bool) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        guard let parsed = HostClipboardParser.parse(rawText, fallbackSender: fallbackSender, nowMs: nowMs) else {
            return (.ignored, false)
        }
        if let sms = ingestExternalMessage(parsed.payload, now: now) {
            return (.ingested(sms), parsed.hasMarker)
        }
        return (.duplicate, parsed.hasMarker)
    }

    /// Pushes a confirmed sent SMS (`box: 2`) to the paired client via LAN/BLE.
    public func pushSentSms(_ sms: HostSms) {
        if let batchData = try? HostControl.encode(HostMsgType.smsBatch, HostSmsBatch(items: [sms], more: false)) {
            emitControl(batchData, priority: .bulk, wakeFirst: false)
        }
        onStateChanged?()
    }

    public func pushTelemetryNow(urgent: Bool = false) {
        let state = simEnumerator.snapshotState()
        guard let emitted = telemetryEngine.evaluate(state: state, urgent: urgent) else { return }
        guard let data = try? HostControl.encode(emitted.type, emitted.delta) else { return }
        ble.sendControl(data, priority: .bulk, wakeFirst: false)
    }

    public func pushCallState(_ call: HostCallInfo) {
        guard let data = try? HostControl.encode(HostMsgType.callState, call) else { return }
        ble.sendControl(data, priority: .urgent, wakeFirst: true)
    }

    public func pushAudioStart(codec: String = "opus", rate: Int = 16000, ms: Int = 20, bitrate: Int = 32000) {
        guard let data = try? HostControl.encode(HostMsgType.audioStart, HostAudioStart(codec: codec, rate: rate, ms: ms, up: true, bitrate: bitrate)) else { return }
        ble.sendControl(data, priority: .urgent, wakeFirst: false)
    }

    public func pushAudioStop() {
        guard let data = try? HostControl.encode(HostMsgType.audioStop, HostEmpty()) else { return }
        ble.sendControl(data, priority: .urgent, wakeFirst: false)
    }

    public func pushDownlinkAudio(_ frame: HostAudioFrame) {
        ble.sendAudio(frame)
    }

    /// Pure protocol dispatcher (also invoked directly by `HostSelfTest` Suite 12).
    public func handleControlMessage(data: Data,
                                     transport: String,
                                     send: @escaping (_ jsonData: Data, _ priority: HostOutboundQueue.Priority, _ wakeFirst: Bool) -> Void) {
        guard let hdr = try? HostControl.header(data) else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        func emit<B: Encodable>(_ type: String, _ body: B, re: Int? = nil, priority: HostOutboundQueue.Priority = .normal, wake: Bool = false) {
            guard let encoded = try? HostControl.encode(type, body, re: re) else { return }
            send(encoded, priority, wake)
        }

        switch hdr.t {
        case HostMsgType.ping:
            let req = (try? HostControl.body(HostPingBody.self, from: data)) ?? HostPingBody(ts: nowMs)
            emit(HostMsgType.pong, HostPingBody(ts: req.ts), re: hdr.id, priority: .urgent)

        case HostMsgType.sync:
            let req = (try? HostControl.body(HostSyncBody.self, from: data)) ?? HostSyncBody()
            lock.lock()
            negotiatedCaps = Set(req.caps ?? []).intersection(Set(Self.advertisedCaps))
            if let client = req.client {
                activeClientName = client.name
                activeClientKind = client.kind
                if let key = activeCentralKey {
                    identity.updateClientInfo(staticKey: key, name: client.name, kind: client.kind)
                }
            }
            if let firstCodec = req.codecs?.first, (firstCodec == "opus" || firstCodec == "pcmu") {
                preferredCodec = firstCodec
            }
            lock.unlock()

            // 1. sms.batch (paged in groups of 25)
            let smsItems = store.smsAfter(id: req.sms)
            if smsItems.isEmpty {
                emit(HostMsgType.smsBatch, HostSmsBatch(items: [], more: false), priority: .bulk)
            } else {
                let pageSize = 25
                var offset = 0
                while offset < smsItems.count {
                    let end = min(offset + pageSize, smsItems.count)
                    let more = end < smsItems.count
                    emit(HostMsgType.smsBatch, HostSmsBatch(items: Array(smsItems[offset..<end]), more: more), priority: .bulk)
                    offset = end
                }
            }

            // 2. calls.batch
            let callItems = store.callsAfter(id: req.calls)
            emit(HostMsgType.callsBatch, HostCallsBatch(items: callItems, more: false), priority: .bulk)

            // 3. contacts.batch
            let contactsSnap = platform?.platformFetchContacts() ?? store.contactsSnapshot()
            if contactsSnap.version != req.contacts || req.contacts.isEmpty {
                emit(HostMsgType.contactsBatch, HostContactsBatch(items: contactsSnap.items, more: false, version: contactsSnap.version, full: true), priority: .bulk)
            }

            // 4. sync.ids, lists, sms.scheduled, sms.unread, status
            emit(HostMsgType.syncIds, store.syncIdRanges(), priority: .bulk)
            emit(HostMsgType.lists, store.blockLists(), priority: .bulk)
            emit(HostMsgType.smsScheduled, HostSmsScheduled(items: store.scheduledSms()), priority: .bulk)
            emit(HostMsgType.smsUnread, HostSmsUnread(ids: store.unreadSmsIds(), all: true), priority: .bulk)
            emit(HostMsgType.status, currentStatusBody(), re: hdr.id, priority: .normal)
            emit(HostMsgType.callList, HostCallList(calls: platform?.platformActiveCalls() ?? []), priority: .urgent)

        case HostMsgType.smsSend:
            guard let req = try? HostControl.body(HostSmsSend.self, from: data) else {
                emit(HostMsgType.smsResult, HostSmsResult(ok: false, state: "failed", err: "bad payload"), re: hdr.id)
                return
            }
            if let platform = platform {
                platform.platformSendSms(to: req.to, body: req.body, sub: req.sub) { result in
                    emit(HostMsgType.smsResult, result, re: hdr.id)
                }
            } else {
                let queuedMsg = HostLanguage.localized("sms.ios_queued")
                _ = store.ingestSms(addr: req.to, body: req.body, box: 4, read: true, sub: req.sub)
                emit(HostMsgType.smsResult, HostSmsResult(ok: true, state: "sent", err: queuedMsg), re: hdr.id)
            }

        case HostMsgType.smsRead:
            if let req = try? HostControl.body(HostSmsRead.self, from: data) {
                let unread = store.markRead(thread: req.thread, upTo: req.upTo)
                emit(HostMsgType.smsUnread, HostSmsUnread(ids: unread, all: true))
            }

        case HostMsgType.smsDelete:
            let req = (try? HostControl.body(HostSmsDelete.self, from: data)) ?? HostSmsDelete()
            let removed = store.deleteSms(ids: req.ids, thread: req.thread)
            emit(HostMsgType.smsDeleted, HostSmsDeleted(ok: true, ids: removed, thread: req.thread), re: hdr.id)

        case HostMsgType.smsSchedule:
            guard let req = try? HostControl.body(HostSmsSchedule.self, from: data) else {
                emit(HostMsgType.smsScheduled, HostSmsScheduled(items: store.scheduledSms(), err: "bad payload"), re: hdr.id)
                return
            }
            let updated = store.scheduleSms(req)
            emit(HostMsgType.smsScheduled, updated, re: hdr.id)

        case HostMsgType.smsUnschedule:
            guard let req = try? HostControl.body(HostSmsUnschedule.self, from: data) else { return }
            let updated = store.unscheduleSms(id: req.id)
            emit(HostMsgType.smsScheduled, updated, re: hdr.id)

        case HostMsgType.contactAdd, HostMsgType.contactSave:
            guard let req = try? HostControl.body(HostContactAdd.self, from: data) else {
                emit(HostMsgType.contactResult, HostContactResult(ok: false, err: "bad payload"), re: hdr.id)
                return
            }
            if let platform = platform {
                let res = (req.id != nil && (req.id ?? 0) > 0) ? platform.platformUpdateContact(req) : platform.platformAddContact(req)
                emit(HostMsgType.contactResult, res, re: hdr.id)
            } else {
                let saved = store.saveContact(HostContact(id: req.id ?? 0, name: req.name, phones: req.phones, emails: req.emails ?? []))
                emit(HostMsgType.contactResult, HostContactResult(ok: true, id: saved.id), re: hdr.id)
            }

        case HostMsgType.contactUpdate:
            guard let req = try? HostControl.body(HostContactAdd.self, from: data) else {
                emit(HostMsgType.contactResult, HostContactResult(ok: false, err: "bad payload"), re: hdr.id)
                return
            }
            if let platform = platform {
                emit(HostMsgType.contactResult, platform.platformUpdateContact(req), re: hdr.id)
            } else {
                let saved = store.saveContact(HostContact(id: req.id ?? 0, name: req.name, phones: req.phones, emails: req.emails ?? []))
                emit(HostMsgType.contactResult, HostContactResult(ok: true, id: saved.id), re: hdr.id)
            }

        case HostMsgType.contactStar:
            guard let req = try? HostControl.body(HostContactStar.self, from: data) else { return }
            if let platform = platform {
                emit(HostMsgType.contactResult, platform.platformStarContact(id: req.id, on: req.on), re: hdr.id)
            } else {
                let ok = store.starContact(id: req.id, on: req.on)
                emit(HostMsgType.contactResult, HostContactResult(ok: ok, id: req.id), re: hdr.id)
            }

        case HostMsgType.contactDelete:
            guard let req = try? HostControl.body(HostContactDelete.self, from: data) else { return }
            if let platform = platform {
                emit(HostMsgType.contactResult, platform.platformDeleteContact(id: req.id), re: hdr.id)
            } else {
                let ok = store.deleteContact(id: req.id)
                emit(HostMsgType.contactResult, HostContactResult(ok: ok, id: req.id), re: hdr.id)
            }

        case HostMsgType.callsDelete:
            let req = (try? HostControl.body(HostCallsDelete.self, from: data)) ?? HostCallsDelete()
            let removed = store.deleteCalls(ids: req.ids, all: req.all)
            emit(HostMsgType.callsDeleted, HostCallsDeleted(ok: true, ids: removed, all: req.all), re: hdr.id)

        case HostMsgType.callDial:
            guard let req = try? HostControl.body(HostCallDial.self, from: data) else {
                emit(HostMsgType.callDialed, HostOkResult(ok: false, err: "bad payload"), re: hdr.id, priority: .urgent)
                return
            }
            if let platform = platform {
                let res = platform.platformDialCall(num: req.num, sub: req.sub)
                emit(HostMsgType.callDialed, HostOkResult(ok: res.ok, err: res.err), re: hdr.id, priority: .urgent)
                if let call = res.call {
                    emit(HostMsgType.callState, call, priority: .urgent, wake: true)
                    emit(HostMsgType.audioStart, HostAudioStart(codec: preferredCodec, rate: preferredCodec == "opus" ? 16000 : 8000, ms: 20, up: true, bitrate: 32000), priority: .urgent)
                }
            } else {
                _ = store.appendCall(num: req.num, type: 2, sub: req.sub)
                emit(HostMsgType.callDialed, HostOkResult(ok: true), re: hdr.id, priority: .urgent)
            }

        case HostMsgType.callAnswer:
            if let req = try? HostControl.body(HostCallRef.self, from: data),
               let call = platform?.platformAnswerCall(cid: req.cid) {
                emit(HostMsgType.callState, call, priority: .urgent)
                emit(HostMsgType.audioStart, HostAudioStart(codec: preferredCodec, rate: preferredCodec == "opus" ? 16000 : 8000, ms: 20, up: true, bitrate: 32000), priority: .urgent)
            }

        case HostMsgType.callReject:
            if let req = try? HostControl.body(HostCallRef.self, from: data),
               let call = platform?.platformRejectCall(cid: req.cid) {
                emit(HostMsgType.callState, call, priority: .urgent)
                emit(HostMsgType.audioStop, HostEmpty(), priority: .urgent)
            }

        case HostMsgType.callEnd:
            if let req = try? HostControl.body(HostCallRef.self, from: data),
               let call = platform?.platformEndCall(cid: req.cid) {
                emit(HostMsgType.callState, call, priority: .urgent)
                emit(HostMsgType.audioStop, HostEmpty(), priority: .urgent)
            }

        case HostMsgType.callHold:
            if let req = try? HostControl.body(HostCallHold.self, from: data),
               let call = platform?.platformHoldCall(cid: req.cid, on: req.on) {
                emit(HostMsgType.callState, call, priority: .urgent)
            }

        case HostMsgType.callMute:
            if let req = try? HostControl.body(HostCallMute.self, from: data) {
                platform?.platformMuteCall(on: req.on)
            }

        case HostMsgType.callDtmf:
            if let req = try? HostControl.body(HostCallDtmf.self, from: data) {
                platform?.platformSendDtmf(cid: req.cid, digit: req.d)
            }

        case HostMsgType.listsSet:
            if let req = try? HostControl.body(HostListsSet.self, from: data) {
                emit(HostMsgType.lists, store.updateList(req), re: hdr.id)
            }

        case HostMsgType.ussdSend, HostMsgType.ussdAlias:
            guard let req = try? HostControl.body(HostUssdSend.self, from: data) else {
                emit(HostMsgType.ussdResult, HostUssdResult(ok: false, err: "bad payload", session: false), re: hdr.id)
                return
            }
            guard HostUssdCode.isValid(req.code) else {
                emit(HostMsgType.ussdResult, HostUssdResult(ok: false, err: "invalid USSD code", session: false), re: hdr.id)
                return
            }
            // Non-jailbroken iOS blocks background USSD; copy code to host clipboard and reply clearly (EN/FA localized).
            DispatchQueue.main.async {
                UIPasteboard.general.string = req.code
            }
            let msg = HostLanguage.localized("ussd.ios_limitation")
            let errText = msg.isEmpty || msg == "ussd.ios_limitation"
                ? "Non-jailbroken iOS cannot run USSD codes in the background. The code was copied to the host clipboard—paste it in the Phone keypad."
                : msg
            emit(HostMsgType.ussdResult, HostUssdResult(ok: false, err: errText, session: false), re: hdr.id)

        case HostMsgType.ussdCancel:
            break

        case HostMsgType.phoneFind:
            let req = (try? HostControl.body(HostPhoneFind.self, from: data)) ?? HostPhoneFind(on: false)
            let res = platform?.platformFindPhone(on: req.on) ?? HostPhoneFinding(on: req.on)
            emit(HostMsgType.phoneFinding, res, re: hdr.id, priority: .urgent)

        case HostMsgType.netGet:
            let net = simEnumerator.currentNetworkFlags()
            emit(HostMsgType.netState, HostNetState(data: true, hotspot: net.hotspot, bt: true, vpn: net.vpn, airplane: false), re: hdr.id)

        case HostMsgType.unpair:
            lock.lock()
            let key = activeCentralKey
            lock.unlock()
            if let key = key {
                identity.forgetClient(staticKey: key)
            }
            ble.disconnectSession(reason: "unpaired")

        case HostMsgType.extEcho:
            guard hdr.id != nil else { return }
            let req = (try? HostControl.body(HostEchoRequest.self, from: data)) ?? HostEchoRequest(ts: nowMs)
            emit(HostMsgType.extEcho, HostEchoReply(ts: req.ts ?? 0, data: req.data, at: nowMs, via: transport), re: hdr.id)

        case HostMsgType.extTelemetry:
            let snap = telemetryEngine.fullSnapshot(state: simEnumerator.snapshotState())
            emit(HostMsgType.extTelemetry, snap, re: hdr.id, priority: .bulk)

        case HostMsgType.extLan:
            if let offer = lanServer.openOffer() {
                emit(HostMsgType.extLan, offer, re: hdr.id, priority: .normal)
            } else {
                emit(HostMsgType.error, HostErrorBody(msg: "no eligible local network interface", t: HostMsgType.extLan, code: "unavailable"), re: hdr.id)
            }

        default:
            if hdr.t.hasPrefix("x."), let reqId = hdr.id {
                emit(HostMsgType.error, HostErrorBody(msg: "unknown extension type", t: hdr.t, code: "unknown-type"), re: reqId)
            }
        }
    }
}

extension HostHub: HostBlePeripheralDelegate {
    public func peripheral(_ peripheral: HostBlePeripheral, didChangeState state: HostBlePeripheral.State) {
        onStateChanged?()
    }

    public func peripheral(_ peripheral: HostBlePeripheral, didEstablishSession centralKey: Data, transport: String) {
        lock.lock()
        activeCentralKey = centralKey
        activeTransport = transport
        lock.unlock()
        telemetryEngine.reset()

        // Push initial status + call.list upon link establishment
        if let statusData = try? HostControl.encode(HostMsgType.status, currentStatusBody()) {
            ble.sendControl(statusData, priority: .normal)
        }
        if let callListData = try? HostControl.encode(HostMsgType.callList, HostCallList(calls: platform?.platformActiveCalls() ?? [])) {
            ble.sendControl(callListData, priority: .urgent)
        }
        onStateChanged?()
    }

    public func peripheral(_ peripheral: HostBlePeripheral, didReceiveControl data: Data, centralKey: Data, transport: String) {
        handleControlMessage(data: data, transport: transport) { [weak self] outData, priority, wake in
            guard let self = self else { return }
            if priority == .bulk, self.lanServer.trySendBulk(outData) {
                return
            }
            self.ble.sendControl(outData, priority: priority, wakeFirst: wake)
        }
    }

    public func peripheral(_ peripheral: HostBlePeripheral, didReceiveAudio frame: HostAudioFrame, centralKey: Data) {
        platform?.platformReceiveUplinkAudio(frame)
    }

    public func peripheral(_ peripheral: HostBlePeripheral, didDisconnect reason: String) {
        lock.lock()
        activeCentralKey = nil
        activeTransport = "none"
        negotiatedCaps.removeAll()
        lock.unlock()
        lanServer.stopAll()
        onStateChanged?()
    }
}
