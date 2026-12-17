import CallKit
import Foundation
import UIKit

/// Bridges cellular call state observation (`CXCallObserver`), `tel://` dial handoff,
/// and local VoIP bridged call control + audio engine (iOS 12–27, zero private APIs).
public final class HostCallBridge: NSObject {
    public weak var hub: HostHub?
    public let audioEngine: HostAudioEngine
    public var onCallsChanged: (([HostCallInfo]) -> Void)?

    private let callObserver = CXCallObserver()
    private let lock = NSLock()
    private var activeCalls: [String: HostCallInfo] = [:]
    public private(set) var isMuted: Bool = false

    public init(audioEngine: HostAudioEngine = HostAudioEngine()) {
        self.audioEngine = audioEngine
        super.init()
        callObserver.setDelegate(self, queue: nil)
        audioEngine.onEncodedFrame = { [weak self] frame in
            self?.hub?.pushDownlinkAudio(frame)
        }
    }

    public func currentCalls() -> [HostCallInfo] {
        lock.lock(); defer { lock.unlock() }
        return Array(activeCalls.values)
    }

    public func dial(num: String, sub: Int? = nil) -> (ok: Bool, call: HostCallInfo?, err: String?) {
        let cleaned = HostPhoneNumber.digits(num)
        guard !cleaned.isEmpty else { return (false, nil, "invalid number") }

        let cid = "host-" + UUID().uuidString.prefix(8)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let info = HostCallInfo(cid: String(cid), num: num, name: nil, state: "dialing", dir: "out", sub: sub, since: nowMs, hold: true)

        lock.lock()
        activeCalls[info.cid] = info
        let snapshot = Array(activeCalls.values)
        lock.unlock()

        _ = hub?.store.appendCall(num: num, dur: 0, type: 2, date: nowMs, sub: sub)
        audioEngine.startCallAudio(codec: .opus)

        // Offer native iOS dialer handoff for cellular calls when app is foregrounded
        if let url = URL(string: "tel://\(cleaned)") {
            DispatchQueue.main.async {
                if UIApplication.shared.applicationState == .active, UIApplication.shared.canOpenURL(url) {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
            }
        }

        onCallsChanged?(snapshot)
        return (true, info, nil)
    }

    public func answer(cid: String) -> HostCallInfo? {
        lock.lock()
        guard var call = activeCalls[cid] else { lock.unlock(); return nil }
        call.state = "active"
        call.since = Int64(Date().timeIntervalSince1970 * 1000)
        activeCalls[cid] = call
        let snapshot = Array(activeCalls.values)
        lock.unlock()
        audioEngine.startCallAudio(codec: .opus)
        onCallsChanged?(snapshot)
        return call
    }

    public func reject(cid: String) -> HostCallInfo? {
        endCall(cid: cid, tone: "busy")
    }

    public func end(cid: String) -> HostCallInfo? {
        endCall(cid: cid, tone: "ended")
    }

    private func endCall(cid: String, tone: String) -> HostCallInfo? {
        lock.lock()
        guard var call = activeCalls.removeValue(forKey: cid) else { lock.unlock(); return nil }
        call.state = "ended"
        call.tone = tone
        let remaining = activeCalls.count
        let snapshot = Array(activeCalls.values)
        lock.unlock()
        if remaining == 0 {
            audioEngine.stopCallAudio()
        }
        onCallsChanged?(snapshot)
        return call
    }

    public func hold(cid: String, on: Bool) -> HostCallInfo? {
        lock.lock()
        guard var call = activeCalls[cid] else { lock.unlock(); return nil }
        call.state = on ? "holding" : "active"
        activeCalls[cid] = call
        let snapshot = Array(activeCalls.values)
        lock.unlock()
        onCallsChanged?(snapshot)
        return call
    }

    public func setMute(on: Bool) {
        isMuted = on
        audioEngine.isMuted = on
    }

    public func sendDtmf(cid: String, digit: String) {
        // Non-jailbroken iOS has no public cellular DTMF injection API; accepted cleanly for bridged VoIP sessions.
        _ = (cid, digit)
    }

    public func receiveUplinkAudio(_ frame: HostAudioFrame) {
        audioEngine.playIncomingFrame(frame)
    }
}

extension HostCallBridge: CXCallObserverDelegate {
    public func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let cid = "sim-" + call.uuid.uuidString.prefix(8)
        let state: String
        if call.hasEnded {
            state = "ended"
        } else if call.isOnHold {
            state = "holding"
        } else if call.hasConnected {
            state = "active"
        } else if call.isOutgoing {
            state = "dialing"
        } else {
            state = "ringing"
        }

        let dir = call.isOutgoing ? "out" : "in"
        let info = HostCallInfo(cid: String(cid), num: "SIM Call", name: nil, state: state, dir: dir,
                                since: Int64(Date().timeIntervalSince1970 * 1000), hold: false,
                                elsewhere: true, at: UIDevice.current.name)

        lock.lock()
        if call.hasEnded {
            activeCalls.removeValue(forKey: info.cid)
        } else {
            activeCalls[info.cid] = info
        }
        let snapshot = Array(activeCalls.values)
        lock.unlock()

        hub?.pushCallState(info)
        onCallsChanged?(snapshot)
    }
}
