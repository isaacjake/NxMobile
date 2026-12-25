import ExternalAccessory
import Foundation
import UIKit

/// Rumble for the GameSir G8+ MFi, through the controller's own ExternalAccessory protocol.
///
/// The engine rumbles a controller through GameController's haptics (Core Haptics, haptics_apple.m). The G8+ MFi advertises
/// them (left and right handle), but they never reach its motors; its vendor protocol does (found by XeniOS,
/// src/xenia/hid/sdl/gamesir_g8_mfi_rumble_profile_ios.cc, BSD: see NOTICE.md). So while a G8+ is connected, player 1's
/// rumble is taken from the engine with `dm_haptics_apple_set_sink` (the hook the engine itself uses for a Switch 2
/// controller) and written to the pad as report 0x04: left motor, enable, right motor, enable, padding. The pad stops its
/// motors when a level is not refreshed for a while, so a non-zero level is resent every 167 ms.
///
/// Player 1 only: the engine does not tell the app which controller is which player, and a G8+ holds the phone, so it is
/// player 1's. When the pad goes away the sink is removed and player 1 gets the engine's own output back (Core Haptics, or
/// the phone's Taptic Engine).
final class GameSirRumble: NSObject, StreamDelegate {
    static let shared = GameSirRumble()

    private static let protocolName = "com.xiaoji.M2boot"
    private static let resendInterval: TimeInterval = 0.167253

    /// `void (*)(const dm_haptic_state *)`, called on the engine's rumble queue with the strength setting and cutoff applied.
    typealias Sink = @convention(c) (UnsafeRawPointer?) -> Void
    /// `void dm_haptics_apple_set_sink(int player, void (*sink)(const dm_haptic_state *))`
    typealias SetSink = @convention(c) (Int32, Sink?) -> Void

    /// dm_haptic_state (hle_haptics.h): `int player; uint64_t epoch; dm_vibration motor[2];` with
    /// dm_vibration `float amplitude_low, frequency_low, amplitude_high, frequency_high;` -- motor[0] at byte 16, motor[1] at 32.
    /// Mixed as the engine mixes for a two-motor controller (erm_mix_f): the strong motor follows the low band, mostly from
    /// the left motor; the weak one the high band, mostly from the right.
    private static let sink: Sink = { state in
        guard let state else { return }
        let leftLow = state.load(fromByteOffset: 16, as: Float.self)
        let leftHigh = state.load(fromByteOffset: 24, as: Float.self)
        let rightLow = state.load(fromByteOffset: 32, as: Float.self)
        let rightHigh = state.load(fromByteOffset: 40, as: Float.self)
        GameSirRumble.shared.request(strong: GameSirRumble.motorLevel(0.85 * leftLow + 0.15 * rightLow),
                                     weak: GameSirRumble.motorLevel(0.15 * leftHigh + 0.85 * rightHigh))
    }

    private static func motorLevel(_ x: Float) -> UInt8 {
        guard x.isFinite else { return 0 }
        return UInt8((min(max(x, 0), 1) * 255).rounded())
    }

    // ---- from the engine's queue: the latest levels, applied on the main thread (coalesced) ----
    private let lock = NSLock()
    private var pendingStrong: UInt8 = 0
    private var pendingWeak: UInt8 = 0
    private var updateScheduled = false
    // diagnostics, under `lock`: what the engine handed over since the last report
    private var statLevels = 0
    private var statNonZero = 0
    private var statMax: UInt8 = 0
    // diagnostics, main thread: packets fully written, stream events seen
    private var statPackets = 0
    private var packetsLogged = 0
    private var bytesRead = 0
    private var reportTimer: Timer?

    // ---- main thread only ----
    private var session: EASession?
    private var current: [UInt8] = [0x04, 0, 0x01, 0, 0x01, 0, 0, 0, 0]
    private var queued: [UInt8]?
    private var writing: [UInt8]?
    private var writingOffset = 0
    private var written: [UInt8]?
    private var resendTimer: Timer?
    private var installed = false
    private var observing = false
    private var appActive = true
    /// While the test buzz plays, the game's levels are not applied (a game sending zeros would cut it at once).
    private var testUntil = Date.distantPast

    /// A new host is loaded (the touch gamepad was just made): take player 1's rumble if a G8+ is connected. The host is a new
    /// one at each boot, so what was installed in an earlier one does not count.
    func attach() {
        dispatchPrecondition(condition: .onQueue(.main))
        startObserving()
        installed = false
        refresh()
    }

    private func request(strong: UInt8, weak: UInt8) {
        lock.lock()
        pendingStrong = strong
        pendingWeak = weak
        statLevels += 1
        if strong != 0 || weak != 0 { statNonZero += 1 }
        statMax = max(statMax, max(strong, weak))
        let alreadyScheduled = updateScheduled
        updateScheduled = true
        lock.unlock()
        if alreadyScheduled { return }
        DispatchQueue.main.async {
            self.lock.lock()
            self.updateScheduled = false
            let s = self.pendingStrong, w = self.pendingWeak
            self.lock.unlock()
            if self.appActive, Date() >= self.testUntil { self.apply(strong: s, weak: w) }
        }
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        EAAccessoryManager.shared().registerForLocalNotifications()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .EAAccessoryDidConnect, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        nc.addObserver(forName: .EAAccessoryDidDisconnect, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.appActive = false
            self?.stopAndClose()
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.appActive = true
        }
    }

    private func accessory() -> EAAccessory? {
        EAAccessoryManager.shared().connectedAccessories.first { a in
            a.isConnected && a.protocolStrings.contains(Self.protocolName)
                && a.manufacturer.range(of: "gamesir", options: .caseInsensitive) != nil
                && a.modelNumber.range(of: "g8", options: .caseInsensitive) != nil
        }
    }

    /// Installs or removes the sink to match whether a G8+ is connected.
    private func refresh() {
        let pad = accessory()
        guard let raw = "dm_haptics_apple_set_sink".withCString({ ibuilder_host_symbol($0) }) else {
            installed = false   // no host loaded (or one without the hook): nothing to take rumble from
            return
        }
        let setSink = unsafeBitCast(raw, to: SetSink.self)
        if let pad, !installed {
            setSink(0, Self.sink)
            installed = true
            startReports()
            RunJournal.app("vibrations : \(pad.manufacturer) \(pad.modelNumber) par son protocole (\(Self.protocolName)), joueur 1")
            // A short buzz when the game starts: proves the pad's protocol reaches its motors, whatever the game sends (some, like
            // Pokkén Tournament DX on this engine, send only zero strengths). The game's own rumble replaces it as soon as it sends any.
            testUntil = Date().addingTimeInterval(0.35)
            apply(strong: 160, weak: 160)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.installed else { return }
                self.lock.lock()
                let s = self.pendingStrong, w = self.pendingWeak
                self.lock.unlock()
                self.apply(strong: s, weak: w)   // back to what the game asks for now
            }
            RunJournal.app("vibrations : petite vibration de test envoyée à la manette GameSir (\(session != nil ? "session ouverte" : "session non ouverte"))")
        } else if pad == nil, installed {
            setSink(0, nil)
            installed = false
            stopAndClose()
            reportTimer?.invalidate()
            reportTimer = nil
            RunJournal.app("vibrations : manette GameSir déconnectée, le joueur 1 revient aux vibrations du moteur")
        }
    }

    /// Every 3 s while something happened: what the engine handed over and what reached the pad, so a silent pad shows where it stops.
    private func startReports() {
        reportTimer?.invalidate()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let levels = self.statLevels, nonZero = self.statNonZero, peak = self.statMax
            self.statLevels = 0; self.statNonZero = 0; self.statMax = 0
            self.lock.unlock()
            let packets = self.statPackets, read = self.bytesRead
            self.statPackets = 0; self.bytesRead = 0
            if levels == 0 && packets == 0 && read == 0 { return }
            RunJournal.app("vibrations : 3 s — \(levels) niveau(x) reçus du moteur (\(nonZero) non nuls, max \(peak)/255), \(packets) paquet(s) écrits, \(read) octet(s) lus de la manette, session \(self.session != nil ? "ouverte" : "fermée")")
        }
        RunLoop.main.add(t, forMode: .common)
        reportTimer = t
    }

    private static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

    // MARK: - Writing the reports (main thread)

    private func apply(strong: UInt8, weak: UInt8) {
        current[1] = strong
        current[3] = weak
        if strong != 0 || weak != 0 {
            startResendTimer()
        } else {
            stopResendTimer()
            if session == nil { return }   // a pad never driven is already still
        }
        if latest != current { enqueue(current) }
    }

    private var latest: [UInt8]? { queued ?? writing ?? written }

    private func enqueue(_ packet: [UInt8]) {
        queued = packet
        if openSession() { flush() }
    }

    private func startResendTimer() {
        guard resendTimer == nil else { return }
        let t = Timer(timeInterval: Self.resendInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.appActive { self.stopResendTimer(); return }
            self.enqueue(self.current)
        }
        RunLoop.main.add(t, forMode: .common)
        resendTimer = t
    }

    private func stopResendTimer() {
        resendTimer?.invalidate()
        resendTimer = nil
    }

    private func openSession() -> Bool {
        if session != nil { return true }
        guard appActive, let pad = accessory() else { return false }
        guard let s = EASession(accessory: pad, forProtocol: Self.protocolName),
              let input = s.inputStream, let output = s.outputStream else {
            RunJournal.app("vibrations : session \(Self.protocolName) refusée par la manette")
            return false
        }
        let streams: [Stream] = [input, output]
        for stream in streams {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
            stream.open()
        }
        session = s
        return true
    }

    private func closeSession() {
        stopResendTimer()
        queued = nil
        writing = nil
        written = nil
        guard let s = session else { return }
        let streams: [Stream?] = [s.inputStream, s.outputStream]
        for stream in streams.compactMap({ $0 }) {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .main, forMode: .default)
        }
        session = nil
    }

    /// Writes what the stream takes now; the rest goes on its space events. A packet half written is finished first.
    private func flush() {
        guard let output = session?.outputStream else { return }
        while output.hasSpaceAvailable {
            if writing == nil {
                guard let next = queued else { return }
                writing = next
                queued = nil
                writingOffset = 0
            }
            guard let packet = writing else { return }
            let n = packet.withUnsafeBufferPointer { buf in
                output.write(buf.baseAddress! + writingOffset, maxLength: packet.count - writingOffset)
            }
            if n <= 0 {
                RunJournal.app("vibrations : écriture vers la manette refusée (\(n))")
                closeSession()
                return
            }
            writingOffset += n
            if writingOffset == packet.count {
                written = packet
                writing = nil
                statPackets += 1
                if packetsLogged < 4 {
                    packetsLogged += 1
                    RunJournal.app("vibrations : paquet écrit vers la manette : \(Self.hex(packet))")
                }
            }
        }
    }

    /// Best effort before the session goes: motors off now, without waiting for a space event.
    private func stopAndClose() {
        stopResendTimer()
        if session != nil {
            current[1] = 0
            current[3] = 0
            if latest != current { enqueue(current) }
        }
        closeSession()
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasBytesAvailable:
            // nothing to read, but the pad stalls if its reports pile up
            guard let input = aStream as? InputStream else { return }
            var buf = [UInt8](repeating: 0, count: 64)
            while input.hasBytesAvailable {
                let n = input.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                if bytesRead == 0 && packetsLogged < 4 { RunJournal.app("vibrations : la manette a envoyé : \(Self.hex(Array(buf[0..<n])))") }
                bytesRead += n
            }
        case .openCompleted:
            RunJournal.app("vibrations : flux \(aStream is OutputStream ? "sortie" : "entrée") ouvert")
        case .hasSpaceAvailable:
            flush()
        case .errorOccurred:
            RunJournal.app("vibrations : erreur du flux \(aStream is OutputStream ? "sortie" : "entrée") : \(aStream.streamError.map { "\($0)" } ?? "inconnue"), session fermée")
            closeSession()
        case .endEncountered:
            RunJournal.app("vibrations : la manette a fermé le flux \(aStream is OutputStream ? "sortie" : "entrée"), session fermée")
            closeSession()
        default:
            break
        }
    }
}
