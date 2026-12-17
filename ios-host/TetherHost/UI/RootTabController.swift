import UIKit

public final class RootTabController: UITabBarController {
    private let hub: HostHub
    private let callBridge: HostCallBridge
    private let initialTabIndex: Int

    public init(hub: HostHub, callBridge: HostCallBridge, initialTabIndex: Int = 0) {
        self.hub = hub
        self.callBridge = callBridge
        self.initialTabIndex = initialTabIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HostTheme.background

        let home = UINavigationController(rootViewController: HomePairingViewController(hub: hub))
        home.tabBarItem = UITabBarItem(
            title: HostTheme.localized("tab.home"),
            image: HostTheme.symbol("dot.radiowaves.left.and.right", fallbackGlyph: "B"),
            tag: 0
        )

        let sim = UINavigationController(rootViewController: SimTelemetryViewController(hub: hub))
        sim.tabBarItem = UITabBarItem(
            title: HostTheme.localized("tab.sim"),
            image: HostTheme.symbol("antenna.radiowaves.left.and.right", fallbackGlyph: "S"),
            tag: 1
        )

        let shortcuts = UINavigationController(rootViewController: ShortcutsWizardViewController(hub: hub))
        shortcuts.tabBarItem = UITabBarItem(
            title: HostTheme.localized("tab.shortcuts"),
            image: HostTheme.symbol("arrow.triangle.2.circlepath", fallbackGlyph: "A"),
            tag: 2
        )

        let pocket = UINavigationController(rootViewController: PocketAwakeViewController(hub: hub))
        pocket.tabBarItem = UITabBarItem(
            title: HostTheme.localized("tab.pocket"),
            image: HostTheme.symbol("moon.fill", fallbackGlyph: "P"),
            tag: 3
        )

        let calls = UINavigationController(rootViewController: VoipCallViewController(hub: hub, callBridge: callBridge))
        calls.tabBarItem = UITabBarItem(
            title: HostTheme.localized("tab.call"),
            image: HostTheme.symbol("phone.fill", fallbackGlyph: "C"),
            tag: 4
        )

        viewControllers = [home, sim, shortcuts, pocket, calls]
        if initialTabIndex >= 0 && initialTabIndex < viewControllers?.count ?? 0 {
            selectedIndex = initialTabIndex
        }
    }
}
