import GameController
import SwiftUI

/// The iPhone's landscape library, as NX2Apple's shell draws it on its side (`CoverFlowView` and `LandscapeGridView`, MIT): two modes,
/// toggled from the top bar and remembered.
/// * Cover Flow: the focused cover blurred behind everything, a deck of square covers whose neighbours turn back, the state and title
///   under the middle card, then the cream primary pill and the game's settings.
/// * Grid: the console's « All Software » wall of square icons, the focused one ringed in cream, with a floating focus dock at the
///   bottom carrying its title and actions.
/// A controller moves the focus (D-pad / left stick; up and down by rows in the grid), A does the primary action, Y or Menu opens the
/// game's sheet, L1 / R1 change tab.
struct ConsoleLandscapeLibraryView: View {
    let items: [ShelfItem]
    @Binding var tab: RootView.Tab
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var chain: ChainRunner
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var queue: BuildQueue
    @EnvironmentObject private var shelf: Shelf
    @ObservedObject private var games = GamesFolder.shared
    @ObservedObject private var remoteCovers = RemoteCovers.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("landscapeLibraryGrid") private var gridMode = false
    @State private var focused: String?
    @State private var gridColumns = 6
    @StateObject private var gamepad = ConsoleGamepadController()

    private var sortedItems: [ShelfItem] {
        Shelf.sort(items.filter { !$0.isCompanion }, by: .recent)
    }

    private var current: ShelfItem? {
        let list = sortedItems
        guard !list.isEmpty else { return nil }
        return list.first { $0.id == focused } ?? list[0]
    }

    var body: some View {
        let _ = shelf.prefsVersion
        let _ = remoteCovers.revision
        let list = sortedItems
        let cur = current

        GeometryReader { geo in
            let short = geo.size.height < 520
            ZStack {
                if gridMode {
                    Theme.ground.ignoresSafeArea()
                } else {
                    ShellCoverBackdrop(item: cur.map(ShelfCover.init))
                }

                VStack(spacing: 0) {
                    topBar(count: list.count, position: (list.firstIndex { $0.id == cur?.id } ?? 0) + 1)
                        .padding(.top, short ? 12 : 16)
                    PreparingBanner(games: games)
                        .padding(.horizontal, 24)

                    if let cur {
                        if gridMode {
                            grid(list, current: cur, size: geo.size)
                        } else {
                            coverFlow(list, current: cur, size: geo.size, short: short)
                        }
                    } else {
                        Spacer()
                        VStack(spacing: 12) {
                            Text("Aucun jeu dans la bibliothèque")
                                .font(Theme.display(16, .semibold))
                                .foregroundStyle(Theme.muted)
                            Button { tab = .build } label: { Label("Ajouter un jeu", systemImage: "plus") }
                                .buttonStyle(PrimaryPillStyle())
                        }
                        Spacer()
                    }
                }
                .overlay(alignment: .bottom) {
                    if let notice = shelf.notice {
                        Text(notice)
                            .font(Theme.body(12, .medium))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Theme.surface.opacity(0.92)))
                            .overlay(Capsule().strokeBorder(Theme.line))
                            .padding(.bottom, gridMode ? 76 : 10)
                            .onTapGesture { shelf.notice = nil }
                    }
                }
            }
        }
        .onAppear {
            if focused == nil { focused = sortedItems.first?.id }
            games.prepare()
            library.refresh()
            configureGamepad()
        }
        .task {
            // a launch straight into landscape shows this library, not LibraryView: the run before it is judged here then
            if let v = await LaunchRecovery.run(library: library, chain: chain, queue: queue, shelf: shelf),
               ResumeBuild.shared.note == nil, shelf.notice == nil {
                shelf.notice = String(localized: "iOS a mis fin au dernier run (\(v.kindText)) — voir le log")
            }
        }
        .onDisappear {
            gamepad.stop()
        }
        .onChange(of: shelf.playing?.id) { _, playing in
            if playing != nil {
                gamepad.isActive = false
                gamepad.stop()
            } else {
                configureGamepad()
            }
        }
        .onChange(of: shelf.sheet?.id) { _, sheet in
            gamepad.isActive = (shelf.playing == nil && sheet == nil)
        }
        .onChange(of: items) { _, _ in updateGamepadHandlers() }
        .onChange(of: tab) { _, _ in updateGamepadHandlers() }
        .onChange(of: gridMode) { _, _ in updateGamepadHandlers() }
        .onChange(of: gridColumns) { _, _ in updateGamepadHandlers() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { games.scan(); library.refresh() }
        }
        .onChange(of: games.files) { _, _ in library.refresh() }
        .onChange(of: sortedItems.map(\.id)) { _, ids in
            if focused == nil || !ids.contains(focused!) { focused = ids.first }
        }
    }

    // MARK: Top bar

    /// « JEUX  3 / 12 » on the left; the tabs, the view toggle and the controller on the right, as chips over the art.
    private func topBar(count: Int, position: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ShellSectionHeading(title: "Jeux", trailing: count > 0 ? "\(position) / \(count)" : nil)
            Spacer(minLength: 12)
            ForEach(RootView.Tab.allCases) { t in
                Button {
                    withAnimation(.snappy(duration: 0.18)) { tab = t }
                } label: {
                    Label(t.title, systemImage: t.symbol).labelStyle(.iconOnly).frame(minWidth: 18)
                }
                .buttonStyle(ShellChipStyle(active: tab == t))
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
            if count > 0 {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { gridMode.toggle() }
                } label: {
                    Image(systemName: gridMode ? "rectangle.stack" : "square.grid.2x2").frame(minWidth: 18)
                }
                .buttonStyle(ShellChipStyle())
                .accessibilityLabel("Cinéma ou grille")
                .accessibilityValue(Text(gridMode ? "Grille" : "Cinéma"))
            }
            if gamepad.connected {
                HStack(spacing: 8) {
                    Image(systemName: "gamecontroller.fill")
                    Text("Manette")
                }
                .font(Theme.body(13, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.black.opacity(0.5))))
                .environment(\.colorScheme, .dark)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 24)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    // MARK: Cover Flow

    private func coverFlow(_ list: [ShelfItem], current: ShelfItem, size: CGSize, short: Bool) -> some View {
        let titleSize: CGFloat = short ? 20 : 28
        // the bar, the title block, the actions and the air between them come first; the deck takes what is left
        let reserved: CGFloat = (short ? 12 : 16) + 44 + titleSize * 2.6 + 34 + 50 + (short ? 30 : 64)
        let cover = max(90, min(size.width * 0.34, (size.height - reserved) / 1.06))
        let focusBinding = Binding<String?>(get: { current.id }, set: { focused = $0 })
        return VStack(spacing: short ? 8 : 20) {
            Spacer(minLength: short ? 2 : 12)
            ShellDeckCarousel(items: list, selectedID: focusBinding, cover: cover) { item in shelf.sheet = item }
            ShellFlowInfo(item: current, titleSize: titleSize, meta: short ? "" : shellMetaLine(current))
            ShellLaunchActions(item: current)
            if let blocked = buildBlockedReason(current) {
                Text(verbatim: blocked)
                    .font(Theme.body(11))
                    .foregroundStyle(Theme.warn)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
            Spacer(minLength: short ? 2 : 12)
        }
        .padding(.horizontal, 24)
    }

    // MARK: Grid

    private func grid(_ list: [ShelfItem], current: ShelfItem, size: CGSize) -> some View {
        let width = max(0, size.width - 48)
        let columns = ShellSquareGrid.columns(width: width, accessibilityText: typeSize.isAccessibilitySize)
        let focusBinding = Binding<String?>(get: { current.id }, set: { focused = $0 })
        return ShellSquareGrid(items: list, selectedID: focusBinding, columns: columns,
                               spacing: width >= 960 ? 16 : 12, radius: width >= 960 ? 14 : 12,
                               bottomInset: 76) { item in shelf.sheet = item }
        .padding(.horizontal, 24)
        .overlay(alignment: .bottom) {
            ShellFocusDock(item: current, showsSubtitle: width >= 680)
                .frame(maxWidth: 720)
                .padding(.horizontal, 24)
                .padding(.bottom, 10)
        }
        .onAppear { gridColumns = columns }
        .onChange(of: columns) { _, c in gridColumns = c }
    }

    /// Why « Build » is greyed for a game not built yet (no prod.keys, a device that cannot run games), nil otherwise.  A missing file is said
    /// by `Shelf.build` when the button is pressed: the button is not greyed for it.
    private func buildBlockedReason(_ item: ShelfItem) -> String? {
        guard item.state == .notBuilt else { return nil }
        return EngineRebuildBannerLogic.buildBlockedReason(hasSource: true, keysNeeded: item.kind != "NUP", keysPresent: library.keysPresent,
                                                           deviceBlockReason: DeviceCompat.blockReason)
    }

    // MARK: Controller

    private func cycleTab(_ delta: Int) {
        let all = RootView.Tab.allCases
        guard let i = all.firstIndex(of: tab) else { return }
        let next = (i + delta + all.count) % all.count
        withAnimation(.snappy(duration: 0.18)) { tab = all[next] }
    }

    private func configureGamepad() {
        updateGamepadHandlers()
        gamepad.start()
    }

    private func updateGamepadHandlers() {
        gamepad.isActive = (shelf.playing == nil && shelf.sheet == nil)
        gamepad.onMove = { delta in
            guard tab == .library else { return }
            let list = sortedItems
            guard !list.isEmpty else { return }
            let idx = list.firstIndex { $0.id == focused } ?? 0
            if gridMode {
                // the wall stops at its edges, as the console's grid does: no wrap from the last icon of a row to the next one
                let col = idx % max(1, gridColumns)
                let next = delta < 0 ? (col > 0 ? idx - 1 : idx) : (col + 1 < gridColumns && idx + 1 < list.count ? idx + 1 : idx)
                focused = list[next].id
            } else {
                let next = (idx + delta + list.count) % list.count
                focused = list[next].id
            }
        }
        gamepad.onMoveRow = { delta in
            guard tab == .library, gridMode else { return }
            let list = sortedItems
            guard !list.isEmpty else { return }
            let idx = list.firstIndex { $0.id == focused } ?? 0
            let next = idx + delta * max(1, gridColumns)
            if delta < 0 {
                if next >= 0 { focused = list[next].id }
            } else if idx / max(1, gridColumns) < (list.count - 1) / max(1, gridColumns) {
                focused = list[min(list.count - 1, next)].id
            }
        }
        gamepad.onTabDelta = { delta in
            cycleTab(delta)
        }
        gamepad.onPrimary = {
            guard tab == .library, let cur = current else { return }
            switch cur.state {
            case .built where !chain.running && DeviceCompat.canRun:
                shelf.play(cur)
            case .notBuilt where (library.keysPresent || cur.kind == "NUP") && DeviceCompat.canRun:
                shelf.build(cur, library: library, chain: chain, queue: queue)
            case .paused where !chain.running && DeviceCompat.canRun:
                shelf.resume(cur, library: library, chain: chain, queue: queue)
            case .cloudOnly:
                if let r = cur.remote { sources.download(r) }
            case .notBuilt:
                // the button is greyed: A says why instead of doing nothing
                shelf.notice = buildBlockedReason(cur)
            case .built, .paused:
                if let why = DeviceCompat.blockReason { shelf.notice = why }
            default:
                break
            }
        }
        gamepad.onDetails = {
            guard tab == .library else { return }
            if let cur = current { shelf.sheet = cur }
        }
    }
}

@MainActor
private final class ConsoleGamepadController: ObservableObject {
    @Published private(set) var connected = false
    var isActive = false
    var onMove: ((Int) -> Void)?
    /// up (-1) and down (1): a row of the grid
    var onMoveRow: ((Int) -> Void)?
    var onTabDelta: ((Int) -> Void)?
    var onPrimary: (() -> Void)?
    var onDetails: (() -> Void)?

    private var connectObs: NSObjectProtocol?
    private var disconnectObs: NSObjectProtocol?
    private var lastStickMove = Date.distantPast
    private var attached: [GCController] = []

    func start() {
        stop()
        attachAll()
        connectObs = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachAll() }
        }
        disconnectObs = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachAll() }
        }
    }

    func stop() {
        if let connectObs { NotificationCenter.default.removeObserver(connectObs) }
        if let disconnectObs { NotificationCenter.default.removeObserver(disconnectObs) }
        connectObs = nil
        disconnectObs = nil
        for c in attached {
            c.extendedGamepad?.valueChangedHandler = nil
            c.extendedGamepad?.dpad.left.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.right.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.up.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.down.pressedChangedHandler = nil
            c.extendedGamepad?.leftThumbstick.yAxis.valueChangedHandler = nil
            c.extendedGamepad?.leftThumbstick.xAxis.valueChangedHandler = nil
            c.extendedGamepad?.leftShoulder.pressedChangedHandler = nil
            c.extendedGamepad?.rightShoulder.pressedChangedHandler = nil
            c.extendedGamepad?.buttonA.pressedChangedHandler = nil
            c.extendedGamepad?.buttonY.pressedChangedHandler = nil
            c.extendedGamepad?.buttonMenu.pressedChangedHandler = nil
        }
        attached.removeAll()
    }

    private func attachAll() {
        for c in attached {
            c.extendedGamepad?.dpad.left.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.right.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.up.pressedChangedHandler = nil
            c.extendedGamepad?.dpad.down.pressedChangedHandler = nil
            c.extendedGamepad?.leftThumbstick.yAxis.valueChangedHandler = nil
            c.extendedGamepad?.leftThumbstick.xAxis.valueChangedHandler = nil
            c.extendedGamepad?.leftShoulder.pressedChangedHandler = nil
            c.extendedGamepad?.rightShoulder.pressedChangedHandler = nil
            c.extendedGamepad?.buttonA.pressedChangedHandler = nil
            c.extendedGamepad?.buttonY.pressedChangedHandler = nil
            c.extendedGamepad?.buttonMenu.pressedChangedHandler = nil
        }
        let controllers = GCController.controllers().filter { $0.extendedGamepad != nil }
        attached = controllers
        connected = !controllers.isEmpty

        for c in controllers {
            c.handlerQueue = .main
            guard let pad = c.extendedGamepad else { continue }
            pad.dpad.left.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onMove?(-1)
            }
            pad.dpad.right.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onMove?(1)
            }
            pad.dpad.up.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onMoveRow?(-1)
            }
            pad.dpad.down.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onMoveRow?(1)
            }
            pad.leftThumbstick.yAxis.valueChangedHandler = { [weak self] _, value in
                guard let self, self.isActive, abs(value) > 0.55 else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastStickMove) >= 0.22 else { return }
                self.lastStickMove = now
                // the stick's y is up-positive; a row down is +1
                self.onMoveRow?(value > 0 ? -1 : 1)
            }
            pad.leftThumbstick.xAxis.valueChangedHandler = { [weak self] _, value in
                guard let self, self.isActive, abs(value) > 0.55 else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastStickMove) >= 0.22 else { return }
                self.lastStickMove = now
                self.onMove?(value > 0 ? 1 : -1)
            }
            pad.leftShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onTabDelta?(-1)
            }
            pad.rightShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onTabDelta?(1)
            }
            pad.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onPrimary?()
            }
            pad.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onDetails?()
            }
            pad.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed, let self, self.isActive else { return }
                self.onDetails?()
            }
        }
    }
}
