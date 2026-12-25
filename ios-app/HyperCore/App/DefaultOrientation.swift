import UIKit

/// The app opens in landscape, however the phone is held.  Info.plist cannot ask for that while portrait stays supported (iOS opens
/// an app upright whenever it may), so the first activation of the app's own window asks its scene to turn.
/// Once per process, and only a starting point: turning the device afterwards rotates the app as before, portrait included.
enum DefaultOrientation {
    private static var observer: NSObjectProtocol?

    /// Called from `HyperCoreApp.init`, before any scene is active (the one-game player of an exported IPA goes through it too).
    static func install() {
        guard observer == nil else { return }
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
