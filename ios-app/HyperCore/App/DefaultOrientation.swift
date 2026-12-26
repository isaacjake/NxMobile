import UIKit

/// « Ouvrir en paysage » (the game settings' Commandes, exported apps only, off by default): while it is on, an exported game
/// (`ExportedGame.isPlayer`) supports landscape alone, so iOS turns it sideways however the phone is held and whatever the Control Centre's
/// portrait lock says: the lock only picks among the orientations an app supports. Info.plist keeps portrait, for the setting off and for
/// the app itself, which is never held in landscape.
enum DefaultOrientation {
    static let key = "open_landscape"
    static let fallback = false
    private static var landscapeOnly: Bool {
        ExportedGame.isPlayer && (UserDefaults.standard.object(forKey: key) as? Bool ?? fallback)
    }

    /// What `AppDelegate` answers for the app's own window (iOS keeps only what Info.plist lists too).
    static var mask: UIInterfaceOrientationMask { landscapeOnly ? .landscape : .all }

    private static var observer: NSObjectProtocol?

    /// Called from `HyperCoreApp.init`, before any scene is active: the first activation of the app's own window turns it.
    static func install() {
        guard landscapeOnly, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
            // delivered on the main queue, which the compiler cannot see from here
            MainActor.assumeIsolated {
                // the external display's scene (External/ExternalDisplay.swift) is never turned
                guard let scene = note.object as? UIWindowScene, scene.session.role == .windowApplication else { return }
                if let done = observer { NotificationCenter.default.removeObserver(done) }
                apply(to: scene)
            }
        }
    }

    /// The setting was changed: the screen follows at once.
    @MainActor static func settingChanged() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.session.role == .windowApplication {
            apply(to: scene)
        }
    }

    @MainActor private static func apply(to scene: UIWindowScene) {
        // iOS asks the app delegate again, for the root and for what is presented over it (the settings sheet, the game)
        for window in scene.windows {
            var top = window.rootViewController
            while let controller = top {
                controller.setNeedsUpdateOfSupportedInterfaceOrientations()
                top = controller.presentedViewController
            }
        }
        guard landscapeOnly, !scene.interfaceOrientation.isLandscape else { return }
        // an iPad window (Split View, Stage Manager) may refuse: it then keeps the orientation it has
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
            RunJournal.app("landscape refused: \(error.localizedDescription)")
        }
    }
}
