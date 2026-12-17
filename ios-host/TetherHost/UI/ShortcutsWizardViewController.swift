import UIKit

/// Zero-jailbreak Apple Shortcuts SMS/iMessage forwarding setup wizard (iOS 12–27, EN + Persian RTL).
public final class ShortcutsWizardViewController: UIViewController {
    private let hub: HostHub

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let countLabel = UILabel()
    private let urlLabel = UILabel()
    private let copyButton = UIButton(type: .system)
    private let testButton = UIButton(type: .system)

    public init(hub: HostHub) {
        self.hub = hub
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
        refreshCount()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshCount()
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

        stack.addArrangedSubview(makeStepCard(
            title: HostTheme.localized("shortcuts.step1.title"),
            body: HostTheme.localized("shortcuts.step1.body")
        ))
        stack.addArrangedSubview(makeStepCard(
            title: HostTheme.localized("shortcuts.step2.title"),
            body: HostTheme.localized("shortcuts.step2.body")
        ))
        stack.addArrangedSubview(makeStepCard(
            title: HostTheme.localized("shortcuts.step3.title"),
            body: HostTheme.localized("shortcuts.step3.body")
        ))

        let templateCard = UIView()
        templateCard.backgroundColor = HostTheme.secondaryBackground
        templateCard.layer.cornerRadius = 12

        urlLabel.text = HostTheme.ltr(HostIngestURLParser.templateURLString())
        urlLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        urlLabel.textColor = HostTheme.accent
        urlLabel.numberOfLines = 0

        countLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        countLabel.textColor = HostTheme.secondaryLabel

        HostTheme.stylePrimaryButton(copyButton, title: HostTheme.localized("shortcuts.copy_url"))
        copyButton.addTarget(self, action: #selector(copyTemplate), for: .touchUpInside)

        HostTheme.styleSecondaryButton(testButton, title: HostTheme.localized("shortcuts.test_ingest"))
        testButton.addTarget(self, action: #selector(runTestIngest), for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [copyButton, testButton])
        btnRow.axis = .horizontal
        btnRow.spacing = 10
        btnRow.distribution = .fillEqually

        let cardStack = UIStackView(arrangedSubviews: [urlLabel, countLabel, btnRow])
        cardStack.axis = .vertical
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        templateCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: templateCard.topAnchor, constant: 14),
            cardStack.leadingAnchor.constraint(equalTo: templateCard.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: templateCard.trailingAnchor, constant: -14),
            cardStack.bottomAnchor.constraint(equalTo: templateCard.bottomAnchor, constant: -14)
        ])
        stack.addArrangedSubview(templateCard)
    }

    private func makeStepCard(title: String, body: String) -> UIView {
        let card = UIView()
        card.backgroundColor = HostTheme.secondaryBackground
        card.layer.cornerRadius = 12

        let t = UILabel()
        t.text = title
        t.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        t.textColor = HostTheme.label
        t.numberOfLines = 0

        let b = UILabel()
        b.text = body
        b.font = UIFont.systemFont(ofSize: 14)
        b.textColor = HostTheme.secondaryLabel
        b.numberOfLines = 0

        let s = UIStackView(arrangedSubviews: [t, b])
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

    private func refreshCount() {
        countLabel.text = String(format: HostTheme.localized("shortcuts.ingested_count"), hub.store.allSmsCount())
    }

    @objc private func copyTemplate() {
        UIPasteboard.general.string = HostIngestURLParser.templateURLString()
        HostTheme.setButtonTitle(copyButton, HostTheme.localized("home.qr.copied"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            HostTheme.setButtonTitle(self.copyButton, HostTheme.localized("shortcuts.copy_url"))
        }
    }

    @objc private func runTestIngest() {
        let payload = HostIngestPayload(from: "+15550100", body: "Tether Host test verification code: 482913")
        _ = hub.ingestExternalMessage(payload)
        refreshCount()
    }
}
