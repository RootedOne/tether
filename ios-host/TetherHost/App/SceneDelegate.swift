import UIKit

@available(iOS 13.0, *)
@objc(TetherHostSceneDelegate)
public final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?

    public func scene(_ scene: UIScene,
                      willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        self.window = win
        let appDelegate = UIApplication.shared.delegate as? AppDelegate
        let isNormal = AppDelegate.configure(window: win, appDelegate: appDelegate)
        if isNormal {
            for ctx in connectionOptions.urlContexts {
                _ = AppDelegate.handleOpenURL(ctx.url)
            }
        }
    }

    public func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for ctx in URLContexts {
            _ = AppDelegate.handleOpenURL(ctx.url)
        }
    }
}
