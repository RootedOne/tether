import UIKit

/// OS-aware zero-jailbreak Apple Shortcuts setup wizard (iOS 15 Space-Trigger + Clipboard + TetherSend,
/// and iOS 17+ Run Immediately + AppIntents), dark-first #2FD3BE theme, full EN + Persian RTL parity (iOS 12–27).
public final class ShortcutsWizardViewController: UIViewController {
    public enum GuideMode: Int {
        case ios15 = 0
        case ios17Plus = 1

        public static func defaultMode(majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> GuideMode {
            majorVersion < 17 ? .ios15 : .ios17Plus
        }
    }

    private let hub: HostHub
    public private(set) var guideMode: GuideMode

    private lazy var scrollView = UIScrollView()
    private lazy var stack = UIStackView()

    private lazy var modeControl = UISegmentedControl()
    private lazy var step1TitleLabel = UILabel()
    private lazy var step1BodyLabel = UILabel()
    private lazy var step2TitleLabel = UILabel()
    private lazy var step2BodyLabel = UILabel()
    private lazy var step3TitleLabel = UILabel()
    private lazy var step3BodyLabel = UILabel()

    private lazy var autoSendSwitch = UISwitch()
    private lazy var forwardClipboardButton = UIButton(type: .system)
    private lazy var clipboardStatusLabel = UILabel()

    private lazy var ingestUrlLabel = UILabel()
    private lazy var resumeUrlLabel = UILabel()
    private lazy var copyIngestButton = UIButton(type: .system)
    private lazy var copyResumeButton = UIButton(type: .system)
    private lazy var openShortcutsButton = UIButton(type: .system)
    private lazy var testTetherSendButton = UIButton(type: .system)
    private lazy var testIngestButton = UIButton(type: .system)
    private lazy var countLabel = UILabel()

    public init(hub: HostHub, initialMode: GuideMode? = nil) {
        self.hub = hub
        self.guideMode = initialMode ?? GuideMode.defaultMode()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = HostTheme.localized("tab.shortcuts")
        view.backgroundColor = HostTheme.background
        setupUI()
        applyGuideMode(guideMode)
        refreshCount()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        autoSendSwitch.isOn = AppDelegate.sharedMessaging.autoSendViaShortcut
        refreshCount()
    }

    public func setGuideMode(_ mode: GuideMode) {
        guideMode = mode
        if isViewLoaded {
            modeControl.selectedSegmentIndex = mode.rawValue
            applyGuideMode(mode)
        }
    }

    /// Exposes the currently rendered step texts for deterministic on-device verification.
    public var renderedStepTextSummary: String {
        guard isViewLoaded else { return "" }
        return [step1TitleLabel.text, step1BodyLabel.text,
                step2TitleLabel.text, step2BodyLabel.text,
                step3TitleLabel.text, step3BodyLabel.text]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        stack.axis = .vertical
        stack.spacing = 14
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

        let intro = UILabel()
        intro.text = HostTheme.localized("shortcuts.intro")
        intro.font = UIFont.systemFont(ofSize: 14)
        intro.textColor = HostTheme.secondaryLabel
        intro.numberOfLines = 0
        stack.addArrangedSubview(intro)

        // OS Guide Mode segmented control (iOS 15 | iOS 17+)
        modeControl.removeAllSegments()
        modeControl.insertSegment(withTitle: HostTheme.localized("shortcuts.mode.ios15"), at: 0, animated: false)
        modeControl.insertSegment(withTitle: HostTheme.localized("shortcuts.mode.ios17"), at: 1, animated: false)
        modeControl.selectedSegmentIndex = guideMode.rawValue
        modeControl.tintColor = HostTheme.accent
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        stack.addArrangedSubview(modeControl)

        // Auto-Send via TetherSend Shortcut toggle card
        stack.addArrangedSubview(makeAutoSendCard())

        // 3 tailored guide cards
        stack.addArrangedSubview(makeStepCard(titleLabel: step1TitleLabel, bodyLabel: step1BodyLabel))
        stack.addArrangedSubview(makeStepCard(titleLabel: step2TitleLabel, bodyLabel: step2BodyLabel))
        stack.addArrangedSubview(makeStepCard(titleLabel: step3TitleLabel, bodyLabel: step3BodyLabel))

        // Clipboard & Actions card
        stack.addArrangedSubview(makeActionsCard())
    }

    private func makeAutoSendCard() -> UIView {
        let card = UIView()
        card.backgroundColor = HostTheme.secondaryBackground
        card.layer.cornerRadius = 12

        let titleLbl = UILabel()
        titleLbl.text = HostTheme.localized("shortcuts.auto_send")
        titleLbl.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = HostTheme.label
        titleLbl.numberOfLines = 0

        let hintLbl = UILabel()
        hintLbl.text = HostTheme.localized("shortcuts.auto_send.hint")
        hintLbl.font = UIFont.systemFont(ofSize: 12)
        hintLbl.textColor = HostTheme.secondaryLabel
        hintLbl.numberOfLines = 0

        autoSendSwitch.onTintColor = HostTheme.accent
        autoSendSwitch.isOn = AppDelegate.sharedMessaging.autoSendViaShortcut
        autoSendSwitch.addTarget(self, action: #selector(autoSendToggled), for: .valueChanged)

        let textStack = UIStackView(arrangedSubviews: [titleLbl, hintLbl])
        textStack.axis = .vertical
        textStack.spacing = 4

        let row = UIStackView(arrangedSubviews: [textStack, autoSendSwitch])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }

    private func makeStepCard(titleLabel: UILabel, bodyLabel: UILabel) -> UIView {
        let card = UIView()
        card.backgroundColor = HostTheme.secondaryBackground
        card.layer.cornerRadius = 12

        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = HostTheme.label
        titleLabel.numberOfLines = 0

        bodyLabel.font = UIFont.systemFont(ofSize: 14)
        bodyLabel.textColor = HostTheme.secondaryLabel
        bodyLabel.numberOfLines = 0

        let s = UIStackView(arrangedSubviews: [titleLabel, bodyLabel])
        s.axis = .vertical
        s.spacing = 6
        s.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            s.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            s.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            s.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }

    private func makeActionsCard() -> UIView {
        let card = UIView()
        card.backgroundColor = HostTheme.secondaryBackground
        card.layer.cornerRadius = 12

        HostTheme.stylePrimaryButton(forwardClipboardButton, title: HostTheme.localized("shortcuts.forward_clipboard"))
        forwardClipboardButton.addTarget(self, action: #selector(forwardClipboardTapped), for: .touchUpInside)

        clipboardStatusLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        clipboardStatusLabel.textColor = HostTheme.accent
        clipboardStatusLabel.numberOfLines = 0
        clipboardStatusLabel.isHidden = true

        ingestUrlLabel.text = HostTheme.ltr(HostResumeEvent.ingestClipboardURLTemplate)
        ingestUrlLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        ingestUrlLabel.textColor = HostTheme.accent
        ingestUrlLabel.numberOfLines = 0

        resumeUrlLabel.text = HostTheme.ltr(HostResumeEvent.resumeURLTemplate)
        resumeUrlLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        resumeUrlLabel.textColor = HostTheme.accent
        resumeUrlLabel.numberOfLines = 0

        HostTheme.styleSecondaryButton(copyIngestButton, title: HostTheme.localized("shortcuts.copy_ingest_url"))
        copyIngestButton.addTarget(self, action: #selector(copyIngestURL), for: .touchUpInside)

        HostTheme.styleSecondaryButton(copyResumeButton, title: HostTheme.localized("shortcuts.copy_resume_url"))
        copyResumeButton.addTarget(self, action: #selector(copyResumeURL), for: .touchUpInside)

        let copyRow = UIStackView(arrangedSubviews: [copyIngestButton, copyResumeButton])
        copyRow.axis = .horizontal
        copyRow.spacing = 10
        copyRow.distribution = .fillEqually

        HostTheme.styleSecondaryButton(openShortcutsButton, title: HostTheme.localized("shortcuts.open_shortcuts"))
        openShortcutsButton.addTarget(self, action: #selector(openShortcutsApp), for: .touchUpInside)

        HostTheme.styleSecondaryButton(testTetherSendButton, title: HostTheme.localized("shortcuts.test_tethersend"))
        testTetherSendButton.addTarget(self, action: #selector(testTetherSendTapped), for: .touchUpInside)

        let shortcutRow = UIStackView(arrangedSubviews: [openShortcutsButton, testTetherSendButton])
        shortcutRow.axis = .horizontal
        shortcutRow.spacing = 10
        shortcutRow.distribution = .fillEqually

        HostTheme.styleSecondaryButton(testIngestButton, title: HostTheme.localized("shortcuts.test_ingest"))
        testIngestButton.addTarget(self, action: #selector(runTestIngest), for: .touchUpInside)

        countLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        countLabel.textColor = HostTheme.secondaryLabel

        let inner = UIStackView(arrangedSubviews: [
            forwardClipboardButton,
            clipboardStatusLabel,
            ingestUrlLabel,
            resumeUrlLabel,
            copyRow,
            shortcutRow,
            testIngestButton,
            countLabel
        ])
        inner.axis = .vertical
        inner.spacing = 10
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)

        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        return card
    }

    private func applyGuideMode(_ mode: GuideMode) {
        let prefix = (mode == .ios15) ? "shortcuts.ios15" : "shortcuts.ios17"
        step1TitleLabel.text = HostTheme.localized("\(prefix).step1.title")
        step1BodyLabel.text = HostTheme.localized("\(prefix).step1.body")
        step2TitleLabel.text = HostTheme.localized("\(prefix).step2.title")
        step2BodyLabel.text = HostTheme.localized("\(prefix).step2.body")
        step3TitleLabel.text = HostTheme.localized("\(prefix).step3.title")
        step3BodyLabel.text = HostTheme.localized("\(prefix).step3.body")
    }

    private func refreshCount() {
        countLabel.text = String(format: HostTheme.localized("shortcuts.ingested_count"), hub.store.allSmsCount())
    }

    @objc private func modeChanged() {
        guideMode = GuideMode(rawValue: modeControl.selectedSegmentIndex) ?? .ios15
        applyGuideMode(guideMode)
    }

    @objc private func autoSendToggled() {
        AppDelegate.sharedMessaging.autoSendViaShortcut = autoSendSwitch.isOn
    }

    @objc private func forwardClipboardTapped() {
        let raw = UIPasteboard.general.string ?? ""
        let res = hub.ingestClipboardText(raw)
        if res.hasMarker {
            UIPasteboard.general.string = ""
        }
        clipboardStatusLabel.isHidden = false
        switch res.outcome {
        case .ingested(let sms):
            clipboardStatusLabel.textColor = HostTheme.accent
            clipboardStatusLabel.text = String(format: HostTheme.localized("shortcuts.clipboard.forwarded"), HostTheme.ltr(sms.addr))
            refreshCount()
        case .duplicate:
            clipboardStatusLabel.textColor = HostTheme.warn
            clipboardStatusLabel.text = HostTheme.localized("shortcuts.clipboard.duplicate")
        case .ignored:
            clipboardStatusLabel.textColor = HostTheme.secondaryLabel
            clipboardStatusLabel.text = HostTheme.localized("shortcuts.clipboard.empty")
        }
    }

    @objc private func copyIngestURL() {
        UIPasteboard.general.string = HostResumeEvent.ingestClipboardURLTemplate
        HostTheme.setButtonTitle(copyIngestButton, HostTheme.localized("home.qr.copied"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            HostTheme.setButtonTitle(self.copyIngestButton, HostTheme.localized("shortcuts.copy_ingest_url"))
        }
    }

    @objc private func copyResumeURL() {
        UIPasteboard.general.string = HostResumeEvent.resumeURLTemplate
        HostTheme.setButtonTitle(copyResumeButton, HostTheme.localized("home.qr.copied"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            HostTheme.setButtonTitle(self.copyResumeButton, HostTheme.localized("shortcuts.copy_resume_url"))
        }
    }

    @objc private func openShortcutsApp() {
        guard let url = URL(string: "shortcuts://") else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    @objc private func testTetherSendTapped() {
        AppDelegate.sharedMessaging.testTetherSend(
            recipient: "+15550100",
            body: "Tether Host TetherSend test"
        )
    }

    @objc private func runTestIngest() {
        let payload = HostIngestPayload(
            from: "+15550100",
            body: "Tether Host test verification code: \(Int.random(in: 100000...999999))"
        )
        _ = hub.ingestExternalMessage(payload)
        refreshCount()
    }
}
