import UIKit

/// VoIP call bridge controls + USSD clipboard helper (iOS 12–27, LTR + Persian RTL).
public final class VoipCallViewController: UIViewController {
    private let hub: HostHub
    private let callBridge: HostCallBridge

    private let stack = UIStackView()
    private let inputField = UITextField()
    private let dialButton = UIButton(type: .system)
    private let ussdButton = UIButton(type: .system)

    private let callCard = UIView()
    private let callStateLabel = UILabel()
    private let callNumberLabel = UILabel()
    private let muteButton = UIButton(type: .system)
    private let holdButton = UIButton(type: .system)
    private let endButton = UIButton(type: .system)

    private let noteLabel = UILabel()
    private var activeCall: HostCallInfo?

    public init(hub: HostHub, callBridge: HostCallBridge) {
        self.hub = hub
        self.callBridge = callBridge
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = HostTheme.localized("call.title")
        view.backgroundColor = HostTheme.background
        setupUI()
        refreshCallUI(callBridge.currentCalls().first)

        callBridge.onCallsChanged = { [weak self] calls in
            DispatchQueue.main.async {
                self?.refreshCallUI(calls.first)
            }
        }
    }

    private func setupUI() {
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        inputField.backgroundColor = HostTheme.secondaryBackground
        inputField.textColor = HostTheme.label
        inputField.font = UIFont.monospacedDigitSystemFont(ofSize: 18, weight: .medium)
        inputField.keyboardType = .phonePad
        inputField.layer.cornerRadius = 10
        inputField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        inputField.leftViewMode = .always
        inputField.attributedPlaceholder = NSAttributedString(
            string: HostTheme.localized("call.dial_placeholder"),
            attributes: [.foregroundColor: HostTheme.secondaryLabel]
        )
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputField.heightAnchor.constraint(equalToConstant: 46).isActive = true
        stack.addArrangedSubview(inputField)

        HostTheme.stylePrimaryButton(dialButton, title: HostTheme.localized("call.dial"))
        dialButton.addTarget(self, action: #selector(dialTapped), for: .touchUpInside)

        HostTheme.styleSecondaryButton(ussdButton, title: HostTheme.localized("call.ussd_copy"))
        ussdButton.addTarget(self, action: #selector(ussdTapped), for: .touchUpInside)

        let actionRow = UIStackView(arrangedSubviews: [dialButton, ussdButton])
        actionRow.axis = .horizontal
        actionRow.spacing = 10
        actionRow.distribution = .fillEqually
        stack.addArrangedSubview(actionRow)

        callCard.backgroundColor = HostTheme.secondaryBackground
        callCard.layer.cornerRadius = 14

        callStateLabel.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        callStateLabel.textColor = HostTheme.accent
        callStateLabel.textAlignment = .center

        callNumberLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold)
        callNumberLabel.textColor = HostTheme.label
        callNumberLabel.textAlignment = .center

        HostTheme.styleSecondaryButton(muteButton, title: HostTheme.localized("call.mute"))
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)

        HostTheme.styleSecondaryButton(holdButton, title: HostTheme.localized("call.hold"))
        holdButton.addTarget(self, action: #selector(holdTapped), for: .touchUpInside)

        HostTheme.styleDangerButton(endButton, title: HostTheme.localized("call.end"))
        endButton.addTarget(self, action: #selector(endTapped), for: .touchUpInside)

        let ctrlRow = UIStackView(arrangedSubviews: [muteButton, holdButton, endButton])
        ctrlRow.axis = .horizontal
        ctrlRow.spacing = 8
        ctrlRow.distribution = .fillEqually

        let cardInner = UIStackView(arrangedSubviews: [callStateLabel, callNumberLabel, ctrlRow])
        cardInner.axis = .vertical
        cardInner.spacing = 12
        cardInner.translatesAutoresizingMaskIntoConstraints = false
        callCard.addSubview(cardInner)
        NSLayoutConstraint.activate([
            cardInner.topAnchor.constraint(equalTo: callCard.topAnchor, constant: 16),
            cardInner.leadingAnchor.constraint(equalTo: callCard.leadingAnchor, constant: 14),
            cardInner.trailingAnchor.constraint(equalTo: callCard.trailingAnchor, constant: -14),
            cardInner.bottomAnchor.constraint(equalTo: callCard.bottomAnchor, constant: -16)
        ])
        stack.addArrangedSubview(callCard)

        noteLabel.text = HostTheme.localized("ussd.ios_limitation")
        noteLabel.font = UIFont.systemFont(ofSize: 13)
        noteLabel.textColor = HostTheme.secondaryLabel
        noteLabel.numberOfLines = 0
        stack.addArrangedSubview(noteLabel)
    }

    private func refreshCallUI(_ call: HostCallInfo?) {
        activeCall = call
        if let call = call {
            callStateLabel.text = HostTheme.localized("call.state.\(call.state)")
            callNumberLabel.text = HostTheme.ltr(call.num)
            muteButton.isEnabled = true
            holdButton.isEnabled = true
            endButton.isEnabled = true
        } else {
            callStateLabel.text = HostTheme.localized("call.none")
            callNumberLabel.text = HostTheme.ltr("—")
            muteButton.isEnabled = false
            holdButton.isEnabled = false
            endButton.isEnabled = false
        }
    }

    @objc private func dialTapped() {
        view.endEditing(true)
        let raw = inputField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return }
        let res = callBridge.dial(num: raw)
        if let call = res.call {
            hub.pushCallState(call)
            refreshCallUI(call)
        }
    }

    @objc private func ussdTapped() {
        view.endEditing(true)
        let raw = inputField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return }
        UIPasteboard.general.string = raw
        noteLabel.text = "\(HostTheme.ltr(raw)) — \(HostTheme.localized("ussd.ios_limitation"))"
    }

    @objc private func muteTapped() {
        callBridge.setMute(on: !callBridge.isMuted)
    }

    @objc private func holdTapped() {
        guard let cid = activeCall?.cid else { return }
        let nextHold = activeCall?.state != "holding"
        if let updated = callBridge.hold(cid: cid, on: nextHold) {
            hub.pushCallState(updated)
            refreshCallUI(updated)
        }
    }

    @objc private func endTapped() {
        guard let cid = activeCall?.cid else { return }
        if let ended = callBridge.end(cid: cid) {
            hub.pushCallState(ended)
            hub.pushAudioStop()
        }
        refreshCallUI(nil)
    }
}
