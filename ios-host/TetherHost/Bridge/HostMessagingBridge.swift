import Foundation
import MessageUI
import UIKit

/// Outgoing SMS hands-free `TetherSend` Shortcut auto-runner + `MFMessageComposeViewController` fallback + scheduled SMS dispatcher (iOS 12–27).
public final class HostMessagingBridge: NSObject {
    public static let autoSendDefaultsKey = "tether.host.auto_send_shortcut"

    private struct PendingShortcutDispatch {
        let id: String
        let to: String
        let body: String
        let sub: Int?
        let wasPocketAwake: Bool
        let completion: (HostSmsResult) -> Void
        let timeoutWork: DispatchWorkItem
    }

    public weak var hub: HostHub?
    public weak var presenter: UIViewController?

    /// Persisted toggle: when true and app is foregrounded, auto-runs the `TetherSend` Shortcut via clipboard envelope.
    /// Defaults to `true` when unset.
    public var autoSendViaShortcut: Bool {
        get {
            (UserDefaults.standard.object(forKey: Self.autoSendDefaultsKey) as? Bool) ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoSendDefaultsKey)
        }
    }

    private var pendingShortcut: PendingShortcutDispatch?
    private var pendingCallback: ((HostSmsResult) -> Void)?
    private var pendingRecipient: String = ""
    private var pendingBody: String = ""
    private var pendingSub: Int?
    private var scheduleTimer: DispatchSourceTimer?

    public override init() {
        super.init()
    }

    public func startScheduleMonitor() {
        guard scheduleTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in
            self?.checkDueScheduledMessages()
        }
        t.resume()
        scheduleTimer = t
    }

    public func stopScheduleMonitor() {
        scheduleTimer?.cancel()
        scheduleTimer = nil
    }

    private func checkDueScheduledMessages() {
        guard let hub = hub else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let due = hub.store.scheduledSms().filter { $0.at <= nowMs && $0.err == nil }
        for item in due {
            _ = hub.store.unscheduleSms(id: item.id)
            sendSms(to: item.to, body: item.body, sub: item.sub) { _ in }
        }
    }

    public func sendSms(to: String, body: String, sub: Int?, completion: @escaping (HostSmsResult) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let isForeground = (UIApplication.shared.applicationState == .active)
            if isForeground && self.autoSendViaShortcut,
               let shortcutURL = HostOutboundEnvelope.shortcutURL() {
                let msgId = UUID().uuidString
                let wasPocket = PocketAwakeViewController.isActive
                let envelope = HostOutboundEnvelope(to: to, body: body).encoded()
                UIPasteboard.general.string = envelope

                self.registerPendingShortcut(id: msgId, to: to, body: body, sub: sub,
                                             wasPocketAwake: wasPocket, completion: completion)

                UIApplication.shared.open(shortcutURL, options: [:]) { [weak self] opened in
                    guard let self = self else { return }
                    if !opened {
                        // Shortcut app unavailable or refused; cancel pending shortcut & fall back cleanly.
                        if let pending = self.pendingShortcut, pending.id == msgId {
                            pending.timeoutWork.cancel()
                            self.pendingShortcut = nil
                        }
                        self.clearOutboundClipboardIfOurs()
                        self.fallbackToComposerOrQueue(to: to, body: body, sub: sub, completion: completion)
                    }
                }
                return
            }

            self.fallbackToComposerOrQueue(to: to, body: body, sub: sub, completion: completion)
        }
    }

    private func registerPendingShortcut(id: String, to: String, body: String, sub: Int?,
                                         wasPocketAwake: Bool, completion: @escaping (HostSmsResult) -> Void) {
        if let prev = pendingShortcut {
            prev.timeoutWork.cancel()
            pendingShortcut = nil
            prev.completion(HostSmsResult(ok: false, state: "failed", err: "superseded"))
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let cur = self.pendingShortcut, cur.id == id else { return }
            self.pendingShortcut = nil
            self.clearOutboundClipboardIfOurs()
            let queuedMsg = HostLanguage.localized("sms.ios_queued")
            _ = self.hub?.store.ingestSms(addr: cur.to, body: cur.body, box: 4, read: true, sub: cur.sub)
            cur.completion(HostSmsResult(ok: true, state: "sent", err: queuedMsg))
        }
        pendingShortcut = PendingShortcutDispatch(id: id, to: to, body: body, sub: sub,
                                                  wasPocketAwake: wasPocketAwake,
                                                  completion: completion, timeoutWork: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 45.0, execute: work)
    }

    /// Testable entry point for registering a pending outbound dispatch without invoking `UIApplication.open`.
    public func beginPendingShortcutForTesting(id: String, to: String, body: String, sub: Int? = nil,
                                               wasPocketAwake: Bool = false,
                                               completion: @escaping (HostSmsResult) -> Void) {
        registerPendingShortcut(id: id, to: to, body: body, sub: sub,
                                wasPocketAwake: wasPocketAwake, completion: completion)
    }

    /// Handles `tetherhost://resume?status=sent[&id=...]` callback from the `TetherSend` Shortcut.
    public func handleResume(_ event: HostResumeEvent) {
        let apply = {
            self.clearOutboundClipboardIfOurs()
            guard let pending = self.pendingShortcut else { return }
            if let eventId = event.id, !eventId.isEmpty, eventId != pending.id {
                // Allow matching by active single pending slot if Shortcut returned a static id, else skip mismatch
                return
            }
            pending.timeoutWork.cancel()
            self.pendingShortcut = nil

            switch event.status {
            case .sent:
                if let sms = self.hub?.store.ingestSms(addr: pending.to, body: pending.body, box: 2, read: true, sub: pending.sub) {
                    self.hub?.pushSentSms(sms)
                }
                pending.completion(HostSmsResult(ok: true, state: "sent"))
            case .cancelled:
                pending.completion(HostSmsResult(ok: false, state: "failed", err: "cancelled"))
            case .failed:
                pending.completion(HostSmsResult(ok: false, state: "failed", err: "send failed"))
            }

            if pending.wasPocketAwake {
                NotificationCenter.default.post(name: PocketAwakeViewController.reenterNotification, object: nil)
            }
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    /// Opens `TetherSend` with a test envelope so users clear iOS 15's one-time Shortcut privacy prompt before pocketing.
    public func testTetherSend(recipient: String, body: String, completion: ((Bool) -> Void)? = nil) {
        DispatchQueue.main.async {
            UIPasteboard.general.string = HostOutboundEnvelope(to: recipient, body: body).encoded()
            guard let url = HostOutboundEnvelope.shortcutURL() else {
                completion?(false)
                return
            }
            UIApplication.shared.open(url, options: [:]) { opened in
                completion?(opened)
            }
        }
    }

    private func clearOutboundClipboardIfOurs() {
        if let current = UIPasteboard.general.string,
           current.hasPrefix(HostOutboundEnvelope.marker) {
            UIPasteboard.general.string = ""
        }
    }

    private func fallbackToComposerOrQueue(to: String, body: String, sub: Int?, completion: @escaping (HostSmsResult) -> Void) {
        let queuedMsg = HostLanguage.localized("sms.ios_queued")
        guard MFMessageComposeViewController.canSendText(),
              let presenter = self.presenter,
              UIApplication.shared.applicationState == .active,
              presenter.presentedViewController == nil else {
            _ = self.hub?.store.ingestSms(addr: to, body: body, box: 4, read: true, sub: sub)
            completion(HostSmsResult(ok: true, state: "sent", err: queuedMsg))
            return
        }

        let vc = MFMessageComposeViewController()
        vc.messageComposeDelegate = self
        vc.recipients = [to]
        vc.body = body
        self.pendingCallback = completion
        self.pendingRecipient = to
        self.pendingBody = body
        self.pendingSub = sub
        presenter.present(vc, animated: true, completion: nil)
    }
}

extension HostMessagingBridge: MFMessageComposeViewControllerDelegate {
    public func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        controller.dismiss(animated: true, completion: nil)
        let cb = pendingCallback
        let to = pendingRecipient
        let body = pendingBody
        let sub = pendingSub
        pendingCallback = nil

        switch result {
        case .sent:
            if let sms = hub?.store.ingestSms(addr: to, body: body, box: 2, read: true, sub: sub) {
                hub?.pushSentSms(sms)
            }
            cb?(HostSmsResult(ok: true, state: "sent"))
        case .cancelled:
            cb?(HostSmsResult(ok: false, state: "failed", err: "cancelled"))
        case .failed:
            cb?(HostSmsResult(ok: false, state: "failed", err: "send failed"))
        @unknown default:
            cb?(HostSmsResult(ok: false, state: "failed", err: "unknown"))
        }
    }
}
