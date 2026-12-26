import UIKit

/// With « Ouvrir en paysage » on (off by default), an exported game (`ExportedGame.isPlayer`) opens in landscape, however the phone is held;
/// the app itself always opens as iOS decides.
/// Info.plist cannot ask for that while portrait stays supported (iOS opens an app upright whenever it may), so the first activation of
/// the app's own window asks its scene to turn.
/// Once per process, and only a starting point: turning the device afterwards rotates the app as before, portrait included.
enum DefaultOrientation {
    /// « Ouvrir en paysage » (the game settings' Commandes, exported apps only): read at the app's start
    static let key = "open_landscape"
    static let fallback = false
    private static var wanted: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }

    private static var observer: NSObjectProtocol?

    /// Called from `HyperCoreApp.init`, before any scene is active.
    static func install() {
        guard ExportedGame.isPlayer, wanted, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
            // delivered on the main queue, which the compiler cannot see from here
            MainActor.assumeIsolated {
                // the external display's scene (External/ExternalDisplay.swift) is never turned
                guard let scene = note.object as? UIWindowScene, scene.session.role == .windowApplication else { return }
                if let done = observer { NotificationCenter.default.removeObserver(done) }
                guard !scene.interfaceOrientation.isLandscape else { return }
                // an iPad window (Split View, Stage Manager) may refuse: it then keeps the orientation it has
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
                    RunJournal.app("landscape at launch refused: \(error.localizedDescription)")
                }
            }
        }
    }
}
