import Foundation
import MessageUI
import UIKit

/// Outgoing SMS composer handoff (`MFMessageComposeViewController`) + scheduled SMS dispatcher (iOS 12–27).
public final class HostMessagingBridge: NSObject {
    public weak var hub: HostHub?
    public weak var presenter: UIViewController?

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
        DispatchQueue.main.async {
            let queuedMsg = NSLocalizedString("sms.ios_queued", comment: "")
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
            _ = hub?.store.ingestSms(addr: to, body: body, box: 2, read: true, sub: sub)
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
