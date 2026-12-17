import Foundation

/// In-app language controller for TetherHost (iOS 12–27).
/// Always defaults to English (`.en`) regardless of iOS system locale until the user explicitly switches to Persian (`.fa`).
public enum HostLanguage: String, CaseIterable {
    case en = "en"
    case fa = "fa"

    public static let defaultsKey = "tether_host_language"

    private static let lock = NSLock()
    private static var cachedLang: HostLanguage?
    private static var runtimeOverride: HostLanguage?
    private static var cachedBundle: Bundle?
    private static let englishBundle: Bundle = {
        if let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        return Bundle.main
    }()

    public var isRTL: Bool { self == .fa }

    public static var current: HostLanguage {
        get {
            lock.lock(); defer { lock.unlock() }
            if let ov = runtimeOverride { return ov }
            if let cached = cachedLang { return cached }
            let stored = UserDefaults.standard.string(forKey: defaultsKey)
            let resolved = stored.flatMap(HostLanguage.init(rawValue:)) ?? .en
            cachedLang = resolved
            cachedBundle = loadBundle(for: resolved)
            return resolved
        }
        set {
            lock.lock()
            runtimeOverride = nil
            cachedLang = newValue
            cachedBundle = loadBundle(for: newValue)
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            lock.unlock()
        }
    }

    public static var hasSavedPreference: Bool {
        UserDefaults.standard.string(forKey: defaultsKey) != nil
    }

    /// Ephemeral process-only language override (used by debug RTL launch sweeps without altering saved preference).
    public static func setRuntimeOverride(_ lang: HostLanguage?) {
        lock.lock()
        runtimeOverride = lang
        if let lang = lang {
            cachedBundle = loadBundle(for: lang)
        } else {
            let resolved = UserDefaults.standard.string(forKey: defaultsKey).flatMap(HostLanguage.init(rawValue:)) ?? .en
            cachedLang = resolved
            cachedBundle = loadBundle(for: resolved)
        }
        lock.unlock()
    }

    public static func resetToDefault() {
        lock.lock()
        runtimeOverride = nil
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        cachedLang = .en
        cachedBundle = englishBundle
        lock.unlock()
    }

    public static func localized(_ key: String) -> String {
        let sentinel = "\u{FFFF}"
        let bundle = activeBundle()
        let primary = bundle.localizedString(forKey: key, value: sentinel, table: nil)
        if primary != sentinel {
            return primary
        }
        let fallback = englishBundle.localizedString(forKey: key, value: sentinel, table: nil)
        if fallback != sentinel {
            return fallback
        }
        return Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    private static func activeBundle() -> Bundle {
        lock.lock(); defer { lock.unlock() }
        if let b = cachedBundle { return b }
        let lang: HostLanguage
        if let ov = runtimeOverride {
            lang = ov
        } else if let cached = cachedLang {
            lang = cached
        } else {
            let stored = UserDefaults.standard.string(forKey: defaultsKey)
            let resolved = stored.flatMap(HostLanguage.init(rawValue:)) ?? .en
            cachedLang = resolved
            lang = resolved
        }
        let loaded = loadBundle(for: lang)
        cachedBundle = loaded
        return loaded
    }

    private static func loadBundle(for lang: HostLanguage) -> Bundle {
        if lang == .en { return englishBundle }
        if let path = Bundle.main.path(forResource: lang.rawValue, ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        return englishBundle
    }
}
