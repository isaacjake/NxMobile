import SwiftUI

// The library's building blocks, drawn as NX2Apple's iOS shell draws its own (`frontend-ios/Sources/ShellUI`: `CoverFlowView`,
// `LandscapeGridView`, `GameLaunchActions`, `StatusLabel`, `ChipButtonStyle`, MIT), wired to this app's `ShelfItem` and `Shelf`.
// Only iOS 17 APIs: the shell's iOS 18 scroll APIs (`ScrollPosition`, `onScrollPhaseChange`) have iOS 17 equivalents here.

// MARK: - The primary action

/// The one primary action of a game, as the shell's cream Play pill: its words, glyph and whether it can be pressed follow the
/// game's state (play, build or queue, resume, see the build, download, cancel the download).
@MainActor
struct ShellPrimaryAction {
    let title: LocalizedStringKey
    let symbol: String
    let enabled: Bool
    /// cancelling a download: the quiet button with red words, never the cream pill
    let destructive: Bool
    let perform: () -> Void

    static func of(_ item: ShelfItem, library: LibraryStore, chain: ChainRunner, sources: SourceStore,
                   queue: BuildQueue, shelf: Shelf) -> ShellPrimaryAction {
        switch item.state {
        case .built:
            return ShellPrimaryAction(title: "Jouer", symbol: "play.fill", enabled: !chain.running && DeviceCompat.canRun,
                                      destructive: false) { shelf.play(item) }
        case .notBuilt:
            return ShellPrimaryAction(title: chain.running ? "Mettre en file" : "Build",
                                      symbol: chain.running ? "list.number" : "hammer.fill",
                                      enabled: (library.keysPresent || item.kind == "NUP") && DeviceCompat.canRun,
                                      destructive: false) { shelf.build(item, library: library, chain: chain, queue: queue) }
        case .paused:
            return ShellPrimaryAction(title: "Reprendre", symbol: "play.fill", enabled: !chain.running && DeviceCompat.canRun,
                                      destructive: false) { shelf.resume(item, library: library, chain: chain, queue: queue) }
        case .building:
            return ShellPrimaryAction(title: "Voir le build", symbol: "list.bullet.rectangle", enabled: true, destructive: false) {
                shelf.requestedBuildTab = "builds"
                shelf.requestedTab = "Build"
            }
        case .cloudOnly:
            return ShellPrimaryAction(title: "Télécharger", symbol: "icloud.and.arrow.down", enabled: true, destructive: false) {
                if let r = item.remote { sources.download(r) }
            }
        case .downloading:
            return ShellPrimaryAction(title: "Annuler", symbol: "xmark",
                                      enabled: sources.downloads[item.remote?.id ?? ""]?.cancellable ?? false,
                                      destructive: true) { if let r = item.remote { sources.cancel(r) } }
        }
    }
}

/// The shell's round icon button beside the primary action (`RoundIconButtonStyle`): white 0.10, a 0.14 hairline.
struct ShellRoundIconStyle: ButtonStyle {
    var size: CGFloat = 50
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 17, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .background(Color.white.opacity(configuration.isPressed ? 0.2 : 0.10), in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.14)))
            .contentShape(Circle())
    }
}

/// A small capsule that sits on top of art (`ChipButtonStyle`): a blur with a dark tint, legible on any cover.
struct ShellChipStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.body(13, .semibold))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .foregroundStyle(active ? Color.black : Color.white)
            .background {
                if active {
                    Capsule().fill(Theme.cream)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.62 : 0.5)))
                }
            }
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(Color.white.opacity(active ? 0 : 0.14)))
            .contentShape(Capsule())
    }
}

/// Play (or what the game needs) and its settings, side by side (`GameLaunchActions`).
struct ShellLaunchActions: View {
    let item: ShelfItem
    var expands = false
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var chain: ChainRunner
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var queue: BuildQueue
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let action = ShellPrimaryAction.of(item, library: library, chain: chain, sources: sources, queue: queue, shelf: shelf)
        HStack(spacing: 12) {
            Group {
                if action.destructive {
                    Button(action: action.perform) { Label(action.title, systemImage: action.symbol) }
                        .buttonStyle(ShellButtonStyle(fills: expands, destructive: true))
                } else {
                    Button(action: action.perform) { Label(action.title, systemImage: action.symbol) }
                        .buttonStyle(PrimaryPillStyle(expands: expands))
                        .opacity(action.enabled ? 1 : 0.45)
                }
            }
            .disabled(!action.enabled)
            .accessibilityValue(Text(verbatim: item.name))
            if item.state == .built || item.state == .notBuilt || item.state == .paused {
                Button { shelf.sheet = item } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(ShellRoundIconStyle())
                    .accessibilityLabel("Réglages de ce jeu")
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: item.state)
    }
}

// MARK: - State and art

/// The state over the title (`StatusLabel`): a dot and the state in the tone's colour, in capitals when prominent. Nothing for a
/// game ready to play: Play already says so.
struct ShellStatusLabel: View {
    let item: ShelfItem
    var prominent = true
    var body: some View {
        if item.state != .built {
            let pill = item.pill
            HStack(spacing: prominent ? 8 : 6) {
                Circle().fill(pill.tone).frame(width: prominent ? 7 : 6, height: prominent ? 7 : 6)
                Text(verbatim: prominent ? pill.text.uppercased() : pill.text)
                    .font(prominent ? Theme.manrope(11.5, .bold, relativeTo: .caption) : Theme.manrope(12.5, .medium, relativeTo: .caption))
                    .tracking(prominent ? 1.3 : 0)
                    .foregroundStyle(pill.tone)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A square cover with what sits on it: the favourite star, the cloud badge, the progress of a build or download.
struct ShellCoverTile: View {
    let item: ShelfItem
    var side: CGFloat
    var radius: CGFloat
    var body: some View {
        let cloud = item.state == .cloudOnly || item.state == .downloading
        CoverView(name: item.name, icon: item.icon, cloud: cloud, radius: radius, initialsSize: max(14, side * 0.28))
            .frame(width: side, height: side)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if UIPrefs.isFavorite(item.favoriteKey) {
                    Image(systemName: "star.fill")
                        .font(.system(size: max(9, side * 0.05), weight: .bold))
                        .foregroundStyle(Theme.warn)
                        .padding(max(5, side * 0.03))
                        .background(Circle().fill(Color.black.opacity(0.68)))
                        .padding(max(6, side * 0.05))
                }
            }
            .overlay(alignment: .topTrailing) {
                if cloud {
                    Image(systemName: "icloud")
                        .font(.system(size: max(10, side * 0.055), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(max(5, side * 0.03))
                        .background(Circle().fill(Color.black.opacity(0.68)))
                        .padding(max(6, side * 0.05))
                }
            }
            .overlay(alignment: .bottom) {
                if item.state == .building || item.state == .downloading {
                    ProgressBar(value: item.progress, height: max(3, side * 0.02), tint: Theme.cream)
                        .padding(.horizontal, side * 0.09)
                        .padding(.bottom, side * 0.07)
                }
            }
    }
}

/// The blurred cover behind the library (`CoverFlowBackdrop`). It crossfades as the focused cover changes.
struct ShellCoverBackdrop: View {
    let item: ShelfCover?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Theme.ground
            if let item {
                CoverView(name: item.name, icon: item.icon, radius: 0, initialsSize: 1)
                    .scaleEffect(1.3)
                    .blur(radius: 60, opaque: true)
                    .saturation(1.25)
                    .opacity(0.75)
                    .id(item.id)
                    .transition(.opacity)
            }
            // darker toward the edges and the bottom, so the type and the covers keep their contrast
            RadialGradient(colors: [.clear, Theme.ground.opacity(0.75)], center: UnitPoint(x: 0.5, y: 0.4),
                           startRadius: 80, endRadius: 900)
            LinearGradient(colors: [Color.black.opacity(0.25), .clear, Theme.ground.opacity(0.85)],
                           startPoint: .top, endPoint: .bottom)
        }
        .animation(reduceMotion ? .linear(duration: 0.12) : .easeInOut(duration: 0.22).delay(0.04), value: item?.id)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What the backdrop needs of the focused game.
struct ShelfCover: Equatable {
    let id: String
    let name: String
    let icon: Data?
    init(_ item: ShelfItem) { id = item.id; name = item.name; icon = item.icon }
}

// MARK: - Cover Flow

/// One snapping carousel, the neighbours turned back a little and tucked behind the middle card: a deck rather than a row
/// (`CoverFlowView.carousel`). A tap on the middle card calls `activate`; a side card only comes to the middle.
struct ShellDeckCarousel: View {
    let items: [ShelfItem]
    @Binding var selectedID: String?
    /// the side of the middle card
    let cover: CGFloat
    let activate: (ShelfItem) -> Void
    @State private var scrolledID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stride = cover * 0.64
        let current = items.firstIndex { $0.id == selectedID } ?? 0
        GeometryReader { geo in
            let centre = geo.frame(in: .global).midX
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        card(item, chosen: index == current)
                            .visualEffect { [flat = reduceMotion] content, proxy in
                                // places from the middle: -1 the neighbour on the left, 1 the one on the right
                                let place = stride > 0 ? (proxy.frame(in: .global).midX - centre) / stride : 0
                                let near = max(-1, min(1, place))
                                let far = place > 1 ? place - 1 : place < -1 ? place + 1 : 0
                                return content
                                    .rotation3DEffect(.degrees(flat ? 0 : -near * 24), axis: (x: 0, y: 1, z: 0), perspective: 0.35)
                                    .scaleEffect(1 - abs(near) * 0.22)
                                    .brightness(-abs(near) * 0.25 - min(abs(far), 1) * 0.1)
                            }
                            .frame(width: stride, height: cover)
                            .zIndex(-Double(abs(index - current)))
                            .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (geo.size.width - stride) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $scrolledID, anchor: .center)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .frame(height: geo.size.height)
        }
        .frame(height: cover * 1.06)
        .sensoryFeedback(.selection, trigger: selectedID)
        .onAppear { scrolledID = selectedID ?? items.first?.id }
        .onChange(of: scrolledID) { _, id in
            if let id, id != selectedID { selectedID = id }
        }
        .onChange(of: selectedID) { _, id in
            // a selection from the controller or a tap scrolls the carousel
            guard let id, id != scrolledID else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { scrolledID = id }
        }
        .accessibilityIdentifier("library.coverflow")
    }

    private func card(_ item: ShelfItem, chosen: Bool) -> some View {
        Button {
            if chosen {
                activate(item)
            } else {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { scrolledID = item.id }
            }
        } label: {
            ShellCoverTile(item: item, side: cover, radius: cover * 0.07)
                .shadow(color: .black.opacity(0.5), radius: cover * 0.05, y: cover * 0.03)
        }
        .buttonStyle(.plain)
        .contextMenu { ItemMenu(item: item) }
        .accessibilityLabel(Text(verbatim: [item.name, item.pill.text].joined(separator: ", ")))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Under the middle card: the state, the title with room for two lines, then one meta line. The space is kept, so nothing moves
/// when the selection changes, only the words crossfade.
struct ShellFlowInfo: View {
    let item: ShelfItem
    var titleSize: CGFloat = 28
    var meta: String = ""
    var body: some View {
        VStack(spacing: titleSize < 22 ? 6 : 10) {
            ShellStatusLabel(item: item)
            Text(verbatim: item.name)
                .font(Theme.manrope(titleSize, .bold, relativeTo: .title))
                .tracking(-titleSize * 0.04)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.35), radius: 10)
                .accessibilityAddTraits(.isHeader)
            if !meta.isEmpty {
                Text(verbatim: meta)
                    .font(Theme.body(13))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .id(item.id)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.16), value: item.id)
        .frame(maxWidth: 560)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// The meta line of a game: version, size, measured frame rate, play time, and where it is or why it is not built.
@MainActor
func shellMetaLine(_ item: ShelfItem) -> String {
    var parts: [String] = []
    if let version = item.version, !version.isEmpty { parts.append(version) }
    if item.size > 0 { parts.append(byteText(item.size)) }
    let tid = item.game?.id ?? item.titleId ?? ""
    if !tid.isEmpty, let rec = SessionTelemetryStore.load(titleID: tid, documentsDir: Engine.documents), rec.avgFps > 0 {
        parts.append(String(localized: "\(String(format: "%.0f", rec.avgFps)) i/s"))
    }
    let playtime = tid.isEmpty ? "" : UIPrefs.formatPlaytime(UIPrefs.playtimeSeconds(for: tid))
    if !playtime.isEmpty { parts.append(playtime) }
    if item.state == .cloudOnly {
        parts.append(item.whereText ?? String(localized: "Sur la NAS"))
    } else if item.state == .notBuilt, let stale = item.staleReason {
        parts.append(stale)
    }
    return parts.joined(separator: " · ")
}

// MARK: - Square grid

/// The square-icon wall (`LandscapeGridView`, the console's « All Software »): the focused icon carries a cream ring and lifts a
/// little. A tap on an icon focuses it; a tap on the focused icon calls `activate`.
struct ShellSquareGrid: View {
    let items: [ShelfItem]
    @Binding var selectedID: String?
    let columns: Int
    var spacing: CGFloat = 12
    var radius: CGFloat = 12
    /// room kept under the last row, for the focus dock floating over it
    var bottomInset: CGFloat = 0
    let activate: (ShelfItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The column count for a width (`LandscapeGridLayout.columns`).
    static func columns(width: CGFloat, accessibilityText: Bool) -> Int {
        let w = width.isFinite ? max(0, width) : 0
        if accessibilityText { return w >= 800 ? 4 : 3 }
        if w < 560 { return 4 }
        if w < 680 { return 5 }
        if w < 1080 { return 6 }
        return 7
    }

    var body: some View {
        let grid = Array(repeating: GridItem(.flexible(), spacing: spacing), count: max(1, columns))
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: grid, spacing: spacing) {
                    ForEach(items) { item in
                        tile(item).id(item.id)
                    }
                }
                .padding(.vertical, 10)
                .padding(.bottom, bottomInset)
            }
            .scrollIndicators(.hidden)
            .onChange(of: selectedID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { proxy.scrollTo(id, anchor: nil) }
            }
        }
        .accessibilityIdentifier("library.grid")
    }

    private func tile(_ item: ShelfItem) -> some View {
        let chosen = item.id == selectedID
        return Button {
            if chosen { activate(item) } else { selectedID = item.id }
        } label: {
            GeometryReader { g in
                ShellCoverTile(item: item, side: g.size.width, radius: radius)
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if chosen {
                    RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                        .strokeBorder(Theme.cream, lineWidth: 2.5)
                        .padding(-4)
                }
            }
            .shadow(color: chosen ? Theme.cream.opacity(0.28) : .black.opacity(0.35), radius: chosen ? 14 : 8, y: chosen ? 6 : 4)
            .scaleEffect(chosen && !reduceMotion ? 1.03 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: chosen)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { ItemMenu(item: item) }
        .accessibilityLabel(Text(verbatim: [item.name, item.pill.text].joined(separator: ", ")))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The floating bar under the grid (`LandscapeGridView.bottomDock`): the focused game's state and title, and its actions.
struct ShellFocusDock: View {
    let item: ShelfItem
    var showsSubtitle = true
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var chain: ChainRunner
    @EnvironmentObject private var sources: SourceStore
    @EnvironmentObject private var queue: BuildQueue
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        let action = ShellPrimaryAction.of(item, library: library, chain: chain, sources: sources, queue: queue, shelf: shelf)
        let subtitle = shellMetaLine(item)
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                if item.state == .built {
                    Circle().fill(Theme.ok).frame(width: 7, height: 7).accessibilityHidden(true)
                } else {
                    ShellStatusLabel(item: item, prominent: false).fixedSize()
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.name)
                        .font(Theme.manrope(15, .bold, relativeTo: .headline))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if showsSubtitle && !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(Theme.body(13))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
                .id(item.id)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button(action: action.perform) {
                    Label(action.title, systemImage: action.symbol)
                        .font(Theme.manrope(14, .bold, relativeTo: .subheadline))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(action.destructive ? Theme.error : Color.black)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .background(action.destructive ? Color.white.opacity(0.12) : Theme.cream, in: Capsule())
                        .opacity(action.enabled ? 1 : 0.55)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!action.enabled)

                Button { shelf.sheet = item } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Réglages de ce jeu")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(minHeight: 52)
        .background {
            Capsule().fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Color.black.opacity(0.45)))
        }
        .environment(\.colorScheme, .dark)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        .animation(.easeInOut(duration: 0.16), value: item.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.focusDock")
    }
}

/// The small cream capitals that open a section, with an optional position such as « 3 / 12 » (`SectionHeading`).
struct ShellSectionHeading: View {
    let title: LocalizedStringKey
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .textCase(.uppercase)
                .font(Theme.manrope(11.5, .semibold, relativeTo: .caption))
                .tracking(1.6)
                .foregroundStyle(Theme.cream.opacity(0.72))
                .accessibilityAddTraits(.isHeader)
            if let trailing {
                Text(verbatim: trailing)
                    .font(Theme.body(12, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.62))
            }
        }
    }
}
