import UIKit

/// « Jouer en paysage » (the game settings' Commandes, exported apps only, off by default): while it is on, an exported game
/// (`ExportedGame.isPlayer`) supports landscape alone from « Jouer » until it is quit, so iOS turns it sideways however the phone is held
/// and whatever the Control Centre's portrait lock says: the lock only picks among the orientations an app supports.
/// The home screen around the game, its sheets and the app itself are never held: they follow the phone and its lock.
enum DefaultOrientation {
    static let key = "open_landscape"
    static let fallback = false
    /// a game is on screen, and the setting was on when it started
    private static var held = false

    /// What `AppDelegate` answers for the app's own window (iOS keeps only what Info.plist lists too).
    static var mask: UIInterfaceOrientationMask { held ? .landscape : .all }

    /// Before the game's screen is shown: it comes up sideways.
    @MainActor static func gameStarts() {
        guard ExportedGame.isPlayer, UserDefaults.standard.object(forKey: key) as? Bool ?? fallback else { return }
        held = true
        refresh()
    }

    /// The game's screen is gone: back to the phone's orientation, portrait when it is locked.
    @MainActor static func gameEnded() {
        guard held else { return }
        held = false
        refresh()
    }

    @MainActor private static func refresh() {
        // the external display's scene (External/ExternalDisplay.swift) is never turned
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.session.role == .windowApplication {
            // iOS asks the app delegate again, for the root and for what is presented over it
            for window in scene.windows {
                var top = window.rootViewController
                while let controller = top {
                    controller.setNeedsUpdateOfSupportedInterfaceOrientations()
                    top = controller.presentedViewController
                }
            }
            guard held else { continue }
            // the new mask is enough to turn the screen; asked outright only if it did not (an iPad window may refuse: it then stays as it is)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard held, !scene.interfaceOrientation.isLandscape else { return }
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
                    RunJournal.app("landscape refused: \(error.localizedDescription)")
                }
            }
        }
    }
}
