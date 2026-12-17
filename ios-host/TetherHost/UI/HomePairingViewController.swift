import UIKit

/// Primary host dashboard: BLE advertising toggle, live pairing QR code (`tether://pair?c=...` & `tether1:...`),
/// 5-min TTL countdown, and paired clients list (iOS 12–27, LTR + Persian RTL).
public final class HomePairingViewController: UIViewController {
    private let hub: HostHub

    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    private let statusCard = UIView()
    private let statusTitleLabel = UILabel()
    private let statusDetailLabel = UILabel()
    private let bleSwitch = UISwitch()

    private let qrCard = UIView()
    private let qrHeaderLabel = UILabel()
    private let qrModeControl = UISegmentedControl()
    private let qrImageView = UIImageView()
    private let qrCodeLabel = UILabel()
    private let qrTtlLabel = UILabel()
    private let regenButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)

    private let pairedCard = UIView()
    private let pairedHeaderLabel = UILabel()
    private let pairedListLabel = UILabel()
    private let clearPairedButton = UIButton(type: .system)

    private let languageCard = UIView()
    private let languageHeaderLabel = UILabel()
    private let languageControl = UISegmentedControl()

    private var activePairing: (code: HostPairingCode, expiresAt: Date)?
    private var ttlTimer: Timer?

    public init(hub: HostHub) {
        self.hub = hub
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        ttlTimer?.invalidate()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = HostTheme.localized("app.title")
        view.backgroundColor = HostTheme.background
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: HostTheme.localized("home.language.button"),
            style: .plain,
            target: self,
            action: #selector(toggleLanguageTapped)
        )
        setupUI()
        if let existing = hub.identity.currentPairingCode() {
            activePairing = existing
            renderQR()
            updateTtlLabel()
        } else {
            regenerateCode()
        }
        refreshState()

        hub.onStateChanged = { [weak self] in
            DispatchQueue.main.async { self?.refreshState() }
        }
        ttlTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateTtlLabel()
        }
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32)
        ])

        buildStatusCard()
        buildQRCard()
        buildPairedCard()
        buildLanguageCard()
    }

    private func styleCard(_ card: UIView) {
        card.backgroundColor = HostTheme.secondaryBackground
        card.layer.cornerRadius = 14
        card.translatesAutoresizingMaskIntoConstraints = false
    }

    private func buildStatusCard() {
        styleCard(statusCard)
        stack.addArrangedSubview(statusCard)

        statusTitleLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        statusTitleLabel.textColor = HostTheme.label
        statusTitleLabel.text = HostTheme.localized("home.ble.toggle")

        statusDetailLabel.font = UIFont.systemFont(ofSize: 13, weight: .regular)
        statusDetailLabel.textColor = HostTheme.accent
        statusDetailLabel.numberOfLines = 0

        bleSwitch.onTintColor = HostTheme.accent
        bleSwitch.isOn = true
        bleSwitch.addTarget(self, action: #selector(toggleBle), for: .valueChanged)

        let textStack = UIStackView(arrangedSubviews: [statusTitleLabel, statusDetailLabel])
        textStack.axis = .vertical
        textStack.spacing = 4

        let row = UIStackView(arrangedSubviews: [textStack, bleSwitch])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        statusCard.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 14),
            row.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -14),
            row.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -14)
        ])
    }

    private func buildQRCard() {
        styleCard(qrCard)
        stack.addArrangedSubview(qrCard)

        qrHeaderLabel.text = HostTheme.localized("home.qr.section")
        qrHeaderLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        qrHeaderLabel.textColor = HostTheme.label

        qrModeControl.removeAllSegments()
        qrModeControl.insertSegment(withTitle: HostTheme.localized("home.qr.mode.link"), at: 0, animated: false)
        qrModeControl.insertSegment(withTitle: HostTheme.localized("home.qr.mode.legacy"), at: 1, animated: false)
        qrModeControl.selectedSegmentIndex = 0
        qrModeControl.tintColor = HostTheme.accent
        qrModeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.backgroundColor = .white
        qrImageView.layer.cornerRadius = 10
        qrImageView.clipsToBounds = true
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            qrImageView.heightAnchor.constraint(equalToConstant: 210),
            qrImageView.widthAnchor.constraint(equalToConstant: 210)
        ])

        let qrContainer = UIView()
        qrContainer.addSubview(qrImageView)
        NSLayoutConstraint.activate([
            qrImageView.centerXAnchor.constraint(equalTo: qrContainer.centerXAnchor),
            qrImageView.topAnchor.constraint(equalTo: qrContainer.topAnchor),
            qrImageView.bottomAnchor.constraint(equalTo: qrContainer.bottomAnchor)
        ])

        qrCodeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        qrCodeLabel.textColor = HostTheme.secondaryLabel
        qrCodeLabel.numberOfLines = 2
        qrCodeLabel.lineBreakMode = .byTruncatingMiddle
        qrCodeLabel.textAlignment = .center

        qrTtlLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        qrTtlLabel.textColor = HostTheme.warn
        qrTtlLabel.textAlignment = .center

        HostTheme.stylePrimaryButton(regenButton, title: HostTheme.localized("home.qr.regenerate"))
        regenButton.addTarget(self, action: #selector(regenerateCode), for: .touchUpInside)

        HostTheme.styleSecondaryButton(copyButton, title: HostTheme.localized("home.qr.copy"))
        copyButton.addTarget(self, action: #selector(copyCode), for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [regenButton, copyButton])
        btnRow.axis = .horizontal
        btnRow.spacing = 10
        btnRow.distribution = .fillEqually

        let inner = UIStackView(arrangedSubviews: [qrHeaderLabel, qrModeControl, qrContainer, qrCodeLabel, qrTtlLabel, btnRow])
        inner.axis = .vertical
        inner.spacing = 12
        inner.translatesAutoresizingMaskIntoConstraints = false
        qrCard.addSubview(inner)

        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: qrCard.topAnchor, constant: 14),
            inner.leadingAnchor.constraint(equalTo: qrCard.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: qrCard.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: qrCard.bottomAnchor, constant: -14)
        ])
    }

    private func buildPairedCard() {
        styleCard(pairedCard)
        stack.addArrangedSubview(pairedCard)

        pairedHeaderLabel.text = HostTheme.localized("home.paired.section")
        pairedHeaderLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        pairedHeaderLabel.textColor = HostTheme.label

        pairedListLabel.font = UIFont.systemFont(ofSize: 14, weight: .regular)
        pairedListLabel.textColor = HostTheme.secondaryLabel
        pairedListLabel.numberOfLines = 0

        clearPairedButton.setTitle(HostTheme.localized("home.unpair.all"), for: .normal)
        clearPairedButton.setTitleColor(HostTheme.danger, for: .normal)
        clearPairedButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        clearPairedButton.addTarget(self, action: #selector(clearPaired), for: .touchUpInside)

        let inner = UIStackView(arrangedSubviews: [pairedHeaderLabel, pairedListLabel, clearPairedButton])
        inner.axis = .vertical
        inner.spacing = 8
        inner.translatesAutoresizingMaskIntoConstraints = false
        pairedCard.addSubview(inner)

        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: pairedCard.topAnchor, constant: 14),
            inner.leadingAnchor.constraint(equalTo: pairedCard.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: pairedCard.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: pairedCard.bottomAnchor, constant: -14)
        ])
    }

    private func buildLanguageCard() {
        styleCard(languageCard)
        stack.addArrangedSubview(languageCard)

        languageHeaderLabel.text = HostTheme.localized("home.language.section")
        languageHeaderLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        languageHeaderLabel.textColor = HostTheme.label

        languageControl.removeAllSegments()
        languageControl.insertSegment(withTitle: HostTheme.localized("home.language.en"), at: 0, animated: false)
        languageControl.insertSegment(withTitle: HostTheme.localized("home.language.fa"), at: 1, animated: false)
        languageControl.selectedSegmentIndex = (HostLanguage.current == .fa) ? 1 : 0
        languageControl.tintColor = HostTheme.accent
        languageControl.addTarget(self, action: #selector(languageSegmentChanged), for: .valueChanged)

        let inner = UIStackView(arrangedSubviews: [languageHeaderLabel, languageControl])
        inner.axis = .vertical
        inner.spacing = 10
        inner.translatesAutoresizingMaskIntoConstraints = false
        languageCard.addSubview(inner)

        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: languageCard.topAnchor, constant: 14),
            inner.leadingAnchor.constraint(equalTo: languageCard.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: languageCard.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: languageCard.bottomAnchor, constant: -14)
        ])
    }

    @objc private func toggleLanguageTapped() {
        let next: HostLanguage = (HostLanguage.current == .en) ? .fa : .en
        AppDelegate.switchLanguage(to: next, selectedTab: 0)
    }

    @objc private func languageSegmentChanged() {
        let target: HostLanguage = (languageControl.selectedSegmentIndex == 1) ? .fa : .en
        guard target != HostLanguage.current else { return }
        AppDelegate.switchLanguage(to: target, selectedTab: 0)
    }

    private func currentQRString() -> String {
        guard let pairing = activePairing else { return "" }
        return qrModeControl.selectedSegmentIndex == 0 ? pairing.code.link : pairing.code.string
    }

    @objc private func regenerateCode() {
        activePairing = hub.identity.openPairingWindow()
        renderQR()
        updateTtlLabel()
    }

    @objc private func modeChanged() {
        renderQR()
    }

    private func renderQR() {
        let str = currentQRString()
        qrImageView.image = HostTheme.makeQRCode(str, dimension: 210)
        qrCodeLabel.text = HostTheme.ltr(str)
    }

    private func updateTtlLabel() {
        guard let pairing = activePairing else {
            qrTtlLabel.text = ""
            return
        }
        let rem = Int(max(0, pairing.expiresAt.timeIntervalSinceNow))
        if rem == 0 {
            regenerateCode()
            return
        }
        let mm = rem / 60
        let ss = rem % 60
        let formatted = HostTheme.ltr(String(format: "%d:%02d", mm, ss))
        qrTtlLabel.text = String(format: HostTheme.localized("home.qr.ttl"), formatted)
    }

    @objc private func copyCode() {
        UIPasteboard.general.string = currentQRString()
        HostTheme.setButtonTitle(copyButton, HostTheme.localized("home.qr.copied"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            HostTheme.setButtonTitle(self.copyButton, HostTheme.localized("home.qr.copy"))
        }
    }

    @objc private func toggleBle() {
        if bleSwitch.isOn {
            hub.ble.startAdvertising()
        } else {
            hub.ble.stopAdvertising()
        }
    }

    @objc private func clearPaired() {
        hub.identity.forgetAllClients()
        hub.ble.disconnectSession(reason: "cleared")
        refreshState()
    }

    private func refreshState() {
        switch hub.ble.state {
        case .advertising(let psm):
            let psmText = psm > 0 ? " · L2CAP \(HostTheme.ltr("PSM \(psm)"))" : ""
            statusDetailLabel.text = HostTheme.localized("home.status.advertising") + psmText
            statusDetailLabel.textColor = HostTheme.accent
        case .connected(let transport):
            statusDetailLabel.text = HostTheme.localized("home.status.connected") + " · " + HostTheme.ltr(transport.uppercased())
            statusDetailLabel.textColor = HostTheme.accent
        case .poweredOff:
            statusDetailLabel.text = HostTheme.localized("home.status.powered_off")
            statusDetailLabel.textColor = HostTheme.warn
        case .unauthorized:
            statusDetailLabel.text = HostTheme.localized("home.status.unauthorized")
            statusDetailLabel.textColor = HostTheme.danger
        case .idle, .unknown:
            statusDetailLabel.text = HostTheme.localized("home.status.idle")
            statusDetailLabel.textColor = HostTheme.secondaryLabel
        }

        let clients = hub.identity.allPairedClients()
        if clients.isEmpty {
            pairedListLabel.text = HostTheme.localized("home.paired.none")
            clearPairedButton.isHidden = true
        } else {
            pairedListLabel.text = clients.map { "• \($0.name) (\(HostTheme.ltr($0.kind)))" }.joined(separator: "\n")
            clearPairedButton.isHidden = false
        }
    }
}
