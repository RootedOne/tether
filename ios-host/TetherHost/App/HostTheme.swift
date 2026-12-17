import CoreImage
import UIKit

/// Dark-first #2FD3BE theme helpers strictly compatible with iOS 12.0 through iOS 27.x.
/// Uses Asset Catalog color sets only; zero raw RGB constructors, zero off-palette colors, zero forced light mode.
public enum HostTheme {
    public static let accent: UIColor = UIColor(named: "AccentColor") ?? .white
    public static let background: UIColor = UIColor(named: "HostBackground") ?? .black
    public static let secondaryBackground: UIColor = UIColor(named: "HostSecondaryBackground") ?? .darkGray
    public static let label: UIColor = UIColor(named: "HostLabel") ?? .white
    public static let secondaryLabel: UIColor = UIColor(named: "HostSecondaryLabel") ?? .lightGray
    public static let warn: UIColor = UIColor(named: "HostWarn") ?? .orange
    public static let danger: UIColor = UIColor(named: "HostDanger") ?? .red

    private static let qrContext = CIContext(options: nil)

    public static var tableViewStyle: UITableView.Style {
        if #available(iOS 13.0, *) {
            return .insetGrouped
        }
        return .grouped
    }

    /// Wraps numbers, USSD codes, battery %, signal bars, and pairing codes in Unicode LRI/PDI
    /// so Persian RTL layouts never invert `+98`, `*140#`, `82%`, or `tether://...`.
    public static func ltr(_ value: String) -> String {
        "\u{2066}\(value)\u{2069}"
    }

    public static func localized(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    public static func symbol(_ systemName: String, fallbackGlyph: String) -> UIImage? {
        if #available(iOS 13.0, *) {
            if let img = UIImage(systemName: systemName) {
                return img
            }
        }
        return renderGlyphImage(fallbackGlyph, size: CGSize(width: 24, height: 24))
    }

    private static func renderGlyphImage(_ text: String, size: CGSize) -> UIImage? {
        UIGraphicsBeginImageContextWithOptions(size, false, 0)
        defer { UIGraphicsEndImageContext() }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        let ns = text as NSString
        let textSize = ns.size(withAttributes: attrs)
        let origin = CGPoint(x: (size.width - textSize.width) / 2.0, y: (size.height - textSize.height) / 2.0)
        ns.draw(at: origin, withAttributes: attrs)
        return UIGraphicsGetImageFromCurrentImageContext()?.withRenderingMode(.alwaysTemplate)
    }

    /// Generates a crisp QR code `UIImage` using CoreImage `CIQRCodeGenerator` (iOS 7–27).
    public static func makeQRCode(_ string: String, dimension: CGFloat = 220) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent
        guard extent.width > 0 && extent.height > 0 else { return nil }
        let scale = max(1.0, floor(dimension / max(extent.width, extent.height)))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = qrContext.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    public static func configureAppearance() {
        if #available(iOS 13.0, *) {
            let nav = UINavigationBarAppearance()
            nav.configureWithOpaqueBackground()
            nav.backgroundColor = background
            nav.titleTextAttributes = [.foregroundColor: label]
            nav.largeTitleTextAttributes = [.foregroundColor: label]
            UINavigationBar.appearance().standardAppearance = nav
            UINavigationBar.appearance().scrollEdgeAppearance = nav
            UINavigationBar.appearance().compactAppearance = nav
            UINavigationBar.appearance().tintColor = accent

            let tab = UITabBarAppearance()
            tab.configureWithOpaqueBackground()
            tab.backgroundColor = secondaryBackground
            UITabBar.appearance().standardAppearance = tab
            if #available(iOS 15.0, *) {
                UITabBar.appearance().scrollEdgeAppearance = tab
            }
            UITabBar.appearance().tintColor = accent
            UITabBar.appearance().unselectedItemTintColor = secondaryLabel
        } else {
            UINavigationBar.appearance().barTintColor = background
            UINavigationBar.appearance().tintColor = accent
            UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: label]
            UINavigationBar.appearance().isTranslucent = false

            UITabBar.appearance().barTintColor = secondaryBackground
            UITabBar.appearance().tintColor = accent
            UITabBar.appearance().isTranslucent = false
        }
    }

    public static func stylePrimaryButton(_ button: UIButton, title: String) {
        if #available(iOS 15.0, *) {
            var cfg = UIButton.Configuration.filled()
            cfg.baseBackgroundColor = accent
            cfg.baseForegroundColor = background
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
                return out
            }
            cfg.title = title
            button.configuration = cfg
        } else {
            button.setTitle(title, for: .normal)
            button.backgroundColor = accent
            button.setTitleColor(background, for: .normal)
            button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            button.layer.cornerRadius = 10
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        }
    }

    public static func styleSecondaryButton(_ button: UIButton, title: String) {
        if #available(iOS 15.0, *) {
            var cfg = UIButton.Configuration.bordered()
            cfg.baseBackgroundColor = secondaryBackground
            cfg.baseForegroundColor = accent
            cfg.background.strokeColor = accent
            cfg.background.strokeWidth = 1
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 14, weight: .medium)
                return out
            }
            cfg.title = title
            button.configuration = cfg
        } else {
            button.setTitle(title, for: .normal)
            button.backgroundColor = secondaryBackground
            button.setTitleColor(accent, for: .normal)
            button.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
            button.layer.cornerRadius = 10
            button.layer.borderWidth = 1
            button.layer.borderColor = accent.cgColor
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        }
    }

    public static func styleDangerButton(_ button: UIButton, title: String) {
        if #available(iOS 15.0, *) {
            var cfg = UIButton.Configuration.filled()
            cfg.baseBackgroundColor = danger
            cfg.baseForegroundColor = .white
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
                return out
            }
            cfg.title = title
            button.configuration = cfg
        } else {
            button.setTitle(title, for: .normal)
            button.backgroundColor = danger
            button.setTitleColor(.white, for: .normal)
            button.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            button.layer.cornerRadius = 10
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        }
    }

    public static func setButtonTitle(_ button: UIButton, _ title: String) {
        if #available(iOS 15.0, *), var cfg = button.configuration {
            cfg.title = title
            button.configuration = cfg
        } else {
            button.setTitle(title, for: .normal)
        }
    }
}
