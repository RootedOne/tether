import UIKit

@UIApplicationMain
public final class AppDelegate: UIResponder, UIApplicationDelegate {
    public enum LaunchMode: Equatable {
        case selfTest
        case benchmark
        case normal(initialTabIndex: Int)
    }

    public var window: UIWindow?

    public static let sharedHub = HostHub()
    public static let sharedAudio = HostAudioEngine()
    public static let sharedCallBridge = HostCallBridge(audioEngine: sharedAudio)
    public static let sharedContacts = HostContacts(localStore: sharedHub.store)
    public static let sharedMessaging = HostMessagingBridge()
    public static let launchTimestamp = CFAbsoluteTimeGetCurrent()

    private static var didWirePlatform = false
    private static weak var activeWindow: UIWindow?
    #if DEBUG
    private static var didStartAutomation = false
    #endif

    public static func applySemanticDirection(for lang: HostLanguage, on window: UIWindow?) {
        let attr: UISemanticContentAttribute = lang.isRTL ? .forceRightToLeft : .forceLeftToRight
        UIView.appearance().semanticContentAttribute = attr
        UINavigationBar.appearance().semanticContentAttribute = attr
        UITabBar.appearance().semanticContentAttribute = attr
        window?.semanticContentAttribute = attr
    }

    public static func switchLanguage(to lang: HostLanguage, selectedTab: Int = 0) {
        HostLanguage.current = lang
        applySemanticDirection(for: lang, on: activeWindow)
        guard let win = activeWindow else { return }
        let root = RootTabController(hub: sharedHub, callBridge: sharedCallBridge, initialTabIndex: selectedTab)
        sharedMessaging.presenter = root
        UIView.transition(with: win, duration: 0.2, options: .transitionCrossDissolve, animations: {
            win.rootViewController = root
        }, completion: nil)
    }

    #if DEBUG
    private static func applyDebugLanguageOverrideIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        for (idx, arg) in args.enumerated() {
            if arg == "-TetherHostLang", idx + 1 < args.count,
               let lang = HostLanguage(rawValue: args[idx + 1].lowercased()) {
                HostLanguage.setRuntimeOverride(lang)
                return
            }
            if arg.hasPrefix("-TetherHostLang=") {
                let raw = String(arg.dropFirst("-TetherHostLang=".count)).lowercased()
                if let lang = HostLanguage(rawValue: raw) {
                    HostLanguage.setRuntimeOverride(lang)
                    return
                }
            }
        }
        if !HostLanguage.hasSavedPreference {
            for (idx, arg) in args.enumerated() where arg == "-AppleLanguages" && idx + 1 < args.count {
                if args[idx + 1].lowercased().contains("fa") {
                    HostLanguage.setRuntimeOverride(.fa)
                    return
                }
            }
        }
    }
    #endif

    public static func resolveLaunchMode() -> LaunchMode {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        if args.contains("-TetherHostSelfTest") || args.contains("--selftest") {
            return .selfTest
        }
        if args.contains("-TetherHostBench") || args.contains("--benchmark") {
            return .benchmark
        }
        #endif

        var rawTab: String?
        for (idx, arg) in args.enumerated() {
            if arg == "-TetherHostDemoTab", idx + 1 < args.count {
                rawTab = args[idx + 1]
                break
            }
            if arg.hasPrefix("-TetherHostDemoTab=") {
                rawTab = String(arg.dropFirst("-TetherHostDemoTab=".count))
                break
            }
        }
        if rawTab == nil {
            rawTab = UserDefaults.standard.string(forKey: "TetherHostDemoTab")
        }

        let tabIndex: Int
        switch rawTab?.lowercased() {
        case "home": tabIndex = 0
        case "sim": tabIndex = 1
        case "shortcuts": tabIndex = 2
        case "pocket": tabIndex = 3
        case "call", "calls": tabIndex = 4
        default: tabIndex = 0
        }
        return .normal(initialTabIndex: tabIndex)
    }

    public func application(_ application: UIApplication,
                            didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = Self.launchTimestamp
        if case .normal = Self.resolveLaunchMode() {
            HostTheme.configureAppearance()
        }

        if #available(iOS 13.0, *) {
            return true
        } else {
            let win = UIWindow(frame: UIScreen.main.bounds)
            self.window = win
            _ = Self.configure(window: win, appDelegate: self)
            return true
        }
    }

    @available(iOS 13.0, *)
    public func application(_ application: UIApplication,
                            configurationForConnecting connectingSceneSession: UISceneSession,
                            options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = SceneDelegate.self
        return cfg
    }

    /// Configures the given `UIWindow` for either iOS 12 (`AppDelegate`) or iOS 13+ (`SceneDelegate`).
    /// Returns `true` when running in `.normal` UI mode, `false` for headless self-test/benchmark modes.
    @discardableResult
    public static func configure(window: UIWindow, appDelegate: AppDelegate?) -> Bool {
        let mode = resolveLaunchMode()
        switch mode {
        case .selfTest:
            let placeholder = UIViewController()
            placeholder.view.backgroundColor = HostTheme.background
            window.rootViewController = placeholder
            window.makeKeyAndVisible()
            #if DEBUG
            if !didStartAutomation {
                didStartAutomation = true
                DispatchQueue.main.async {
                    HostSelfTest.runAllAndExit()
                }
            }
            #endif
            return false

        case .benchmark:
            let placeholder = UIViewController()
            placeholder.view.backgroundColor = HostTheme.background
            window.rootViewController = placeholder
            window.makeKeyAndVisible()
            #if DEBUG
            if !didStartAutomation {
                didStartAutomation = true
                DispatchQueue.main.async {
                    HostBenchmark.runAllAndExit()
                }
            }
            #endif
            return false

        case .normal(let initialTabIndex):
            activeWindow = window
            #if DEBUG
            applyDebugLanguageOverrideIfRequested()
            #endif
            applySemanticDirection(for: HostLanguage.current, on: window)
            let root = RootTabController(hub: sharedHub, callBridge: sharedCallBridge, initialTabIndex: initialTabIndex)
            sharedMessaging.presenter = root
            window.rootViewController = root
            window.tintColor = HostTheme.accent
            window.makeKeyAndVisible()
            if !didWirePlatform {
                didWirePlatform = true
                sharedCallBridge.hub = sharedHub
                sharedMessaging.hub = sharedHub
                sharedHub.platform = appDelegate
                DispatchQueue.main.async {
                    sharedMessaging.startScheduleMonitor()
                    sharedHub.ble.startAdvertising()
                }
            }
            return true
        }
    }

    public static func handleOpenURL(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "tetherhost" {
            let host = url.host?.lowercased() ?? ""
            let path = url.path.lowercased()
            if host == "ingest-clipboard" || path == "/ingest-clipboard" || path == "ingest-clipboard" {
                let raw = UIPasteboard.general.string ?? ""
                let res = sharedHub.ingestClipboardText(raw)
                if res.hasMarker {
                    UIPasteboard.general.string = ""
                }
                return true
            }
        }
        if let resume = HostResumeEvent.parse(url) {
            sharedMessaging.handleResume(resume)
            return true
        }
        if let payload = HostIngestURLParser.parse(url) {
            _ = sharedHub.ingestExternalMessage(payload)
            return true
        }
        return false
    }

    public func application(_ app: UIApplication,
                            open url: URL,
                            options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        Self.handleOpenURL(url)
    }
}

extension AppDelegate: HostPlatformBridge {
    public func platformSendSms(to: String, body: String, sub: Int?, completion: @escaping (HostSmsResult) -> Void) {
        Self.sharedMessaging.sendSms(to: to, body: body, sub: sub, completion: completion)
    }

    public func platformFetchContacts() -> (items: [HostContact], version: String)? {
        Self.sharedContacts.fetchContacts()
    }

    public func platformAddContact(_ req: HostContactAdd) -> HostContactResult {
        Self.sharedContacts.addContact(req)
    }

    public func platformUpdateContact(_ req: HostContactAdd) -> HostContactResult {
        Self.sharedContacts.updateContact(req)
    }

    public func platformStarContact(id: Int64, on: Bool) -> HostContactResult {
        Self.sharedContacts.starContact(id: id, on: on)
    }

    public func platformDeleteContact(id: Int64) -> HostContactResult {
        Self.sharedContacts.deleteContact(id: id)
    }

    public func platformDialCall(num: String, sub: Int?) -> (ok: Bool, call: HostCallInfo?, err: String?) {
        Self.sharedCallBridge.dial(num: num, sub: sub)
    }

    public func platformAnswerCall(cid: String) -> HostCallInfo? {
        Self.sharedCallBridge.answer(cid: cid)
    }

    public func platformRejectCall(cid: String) -> HostCallInfo? {
        Self.sharedCallBridge.reject(cid: cid)
    }

    public func platformEndCall(cid: String) -> HostCallInfo? {
        Self.sharedCallBridge.end(cid: cid)
    }

    public func platformHoldCall(cid: String, on: Bool) -> HostCallInfo? {
        Self.sharedCallBridge.hold(cid: cid, on: on)
    }

    public func platformMuteCall(on: Bool) {
        Self.sharedCallBridge.setMute(on: on)
    }

    public func platformSendDtmf(cid: String, digit: String) {
        Self.sharedCallBridge.sendDtmf(cid: cid, digit: digit)
    }

    public func platformActiveCalls() -> [HostCallInfo] {
        Self.sharedCallBridge.currentCalls()
    }

    public func platformFindPhone(on: Bool) -> HostPhoneFinding {
        Self.sharedAudio.setFindPhone(on: on) {
            if let data = try? HostControl.encode(HostMsgType.phoneFinding, HostPhoneFinding(on: false)) {
                Self.sharedHub.ble.sendControl(data, priority: .urgent)
            }
        }
        return HostPhoneFinding(on: on)
    }

    public func platformReceiveUplinkAudio(_ frame: HostAudioFrame) {
        Self.sharedCallBridge.receiveUplinkAudio(frame)
    }
}
