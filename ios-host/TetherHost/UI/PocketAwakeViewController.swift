import UIKit

/// OLED pocket keep-awake screen: disables idle timer, dims screen cleanly, and shows dim BLE + battery status (iOS 12–27).
public final class PocketAwakeViewController: UIViewController {
    public static private(set) var isActive: Bool = false
    public static let reenterNotification = Notification.Name("app.tether.host.pocket.reenter")

    private let hub: HostHub

    private let normalContainer = UIView()
    private let hintLabel = UILabel()
    private let enterButton = UIButton(type: .system)

    private let dimOverlay = UIView()
    private let clockLabel = UILabel()
    private let telemetryLabel = UILabel()
    private let exitHintLabel = UILabel()

    private var savedBrightness: CGFloat = 0.5
    private var isPocketActive = false
    private var tickTimer: Timer?

    public init(hub: HostHub) {
        self.hub = hub
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        tickTimer?.invalidate()
        exitPocketMode()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = HostTheme.localized("tab.pocket")
        view.backgroundColor = HostTheme.background
        setupNormalUI()
        setupDimOverlay()
        updatePocketReadout()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReenterNotification),
            name: Self.reenterNotification,
            object: nil
        )
    }

    @objc private func handleReenterNotification() {
        DispatchQueue.main.async { [weak self] in
            self?.enterPocketMode()
        }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isPocketActive { exitPocketMode() }
    }

    private func setupNormalUI() {
        normalContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(normalContainer)

        let titleLbl = UILabel()
        titleLbl.text = HostTheme.localized("pocket.title")
        titleLbl.font = UIFont.systemFont(ofSize: 22, weight: .bold)
        titleLbl.textColor = HostTheme.label
        titleLbl.textAlignment = .center
        titleLbl.numberOfLines = 0

        hintLabel.text = HostTheme.localized("pocket.hint")
        hintLabel.font = UIFont.systemFont(ofSize: 15)
        hintLabel.textColor = HostTheme.secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0

        HostTheme.stylePrimaryButton(enterButton, title: HostTheme.localized("pocket.enable"))
        if #available(iOS 15.0, *) {
            // Sized by UIButton.Configuration contentInsets
        } else {
            enterButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        }
        enterButton.addTarget(self, action: #selector(enterPocketMode), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLbl, hintLabel, enterButton])
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        normalContainer.addSubview(stack)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            normalContainer.topAnchor.constraint(equalTo: guide.topAnchor),
            normalContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            normalContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            normalContainer.bottomAnchor.constraint(equalTo: guide.bottomAnchor),

            stack.centerYAnchor.constraint(equalTo: normalContainer.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: normalContainer.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: normalContainer.trailingAnchor, constant: -24)
        ])
    }

    private func setupDimOverlay() {
        dimOverlay.backgroundColor = .black
        dimOverlay.isHidden = true
        dimOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimOverlay)

        clockLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 48, weight: .light)
        clockLabel.textColor = HostTheme.secondaryLabel
        clockLabel.textAlignment = .center

        telemetryLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        telemetryLabel.textColor = HostTheme.accent
        telemetryLabel.textAlignment = .center
        telemetryLabel.numberOfLines = 0

        exitHintLabel.text = HostTheme.localized("pocket.tap_exit")
        exitHintLabel.font = UIFont.systemFont(ofSize: 12)
        exitHintLabel.textColor = HostTheme.secondaryLabel
        exitHintLabel.textAlignment = .center

        let s = UIStackView(arrangedSubviews: [clockLabel, telemetryLabel, exitHintLabel])
        s.axis = .vertical
        s.spacing = 14
        s.translatesAutoresizingMaskIntoConstraints = false
        dimOverlay.addSubview(s)

        NSLayoutConstraint.activate([
            dimOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            dimOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            s.centerYAnchor.constraint(equalTo: dimOverlay.centerYAnchor),
            s.leadingAnchor.constraint(equalTo: dimOverlay.leadingAnchor, constant: 20),
            s.trailingAnchor.constraint(equalTo: dimOverlay.trailingAnchor, constant: -20)
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(exitPocketMode))
        doubleTap.numberOfTapsRequired = 2
        dimOverlay.addGestureRecognizer(doubleTap)
    }

    @objc private func enterPocketMode() {
        guard !isPocketActive else { return }
        isPocketActive = true
        Self.isActive = true
        savedBrightness = UIScreen.main.brightness
        UIScreen.main.brightness = 0.05
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isProximityMonitoringEnabled = true
        navigationController?.setNavigationBarHidden(true, animated: true)
        tabBarController?.tabBar.isHidden = true
        dimOverlay.isHidden = false
        updatePocketReadout()

        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.updatePocketReadout()
        }
    }

    @objc private func exitPocketMode() {
        guard isPocketActive else { return }
        isPocketActive = false
        Self.isActive = false
        tickTimer?.invalidate()
        tickTimer = nil
        UIScreen.main.brightness = savedBrightness
        UIApplication.shared.isIdleTimerDisabled = false
        UIDevice.current.isProximityMonitoringEnabled = false
        dimOverlay.isHidden = true
        navigationController?.setNavigationBarHidden(false, animated: true)
        tabBarController?.tabBar.isHidden = false
    }

    private func updatePocketReadout() {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        clockLabel.text = HostTheme.ltr(fmt.string(from: Date()))

        let bat = hub.simEnumerator.currentBattery()
        let bleStr: String
        switch hub.ble.state {
        case .connected(let t): bleStr = t.uppercased()
        case .advertising: bleStr = "ADV"
        default: bleStr = "OFF"
        }
        telemetryLabel.text = "\(HostTheme.localized("pocket.ble")): \(HostTheme.ltr(bleStr))  ·  \(HostTheme.localized("pocket.battery")): \(HostTheme.ltr("\(bat.level)%"))"
    }
}
