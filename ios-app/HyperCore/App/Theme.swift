import SwiftUI
import ImageIO

/// The palette of NX2Apple's iOS shell (`frontend-ios/Sources/ShellUI/ShellStyle.swift`, `ShellPalette`): a near-black
/// ground, cards one step lighter with a 0.08 white hairline, white type, and ONE accent, cream `#FFF0D6`, which carries
/// black type (the hero's Play pill, the selected segment, a focused cover's ring). Green for ready, amber for attention.
enum Theme {
    /// `ShellPalette.background` (0.055, 0.055, 0.06)
    static let ground = Color(red: 0.055, green: 0.055, blue: 0.06)
    /// cards (`ShellPalette.surface`, 0.10, 0.10, 0.11)
    static let surface = Color(red: 0.10, green: 0.10, blue: 0.11)
    /// secondary buttons, tiles: white 0.055 over a card, made opaque
    static let raised = Color(red: 0.145, green: 0.145, blue: 0.155)
    /// sheets and the sidebar
    static let sheet = Color(red: 0.075, green: 0.075, blue: 0.082)
    static let panel = surface
    static let text = Color.white.opacity(0.92)
    /// `ShellPalette.muted`
    static let muted = Color(red: 0.57, green: 0.58, blue: 0.61)
    static let dim = Color.white.opacity(0.55)
    /// `ShellPalette.ready`
    static let ok = Color(red: 0.25, green: 0.84, blue: 0.47)
    /// `ShellPalette.attention`
    static let warn = Color(red: 1, green: 0.78, blue: 0.24)
    static let error = Color(red: 1, green: 0.42, blue: 0.40)
    static let experimental = Color(hex: 0xFB7185)
    /// `ShellPalette.cream`: the one accent, for the primary action, selection, icons, numbers and badges
    static let cream = Color(red: 1, green: 0.94, blue: 0.84)
    static let accent = cream
    /// filled buttons use the same cream as the shell's Play pill
    static let deepAccent = cream
    static let tint = accent
    /// text on the accent: black, as on the shell's cream capsules
    static let onAccent = Color.black
    /// `ShellPalette.hairline`
    static let line = Color.white.opacity(0.08)
    static let edge = Color.white.opacity(0.14)

    static let cardRadius: CGFloat = 16
    static let inset: CGFloat = 18

    /// Manrope (NX2Apple's one interface face, a variable font registered in Info.plist) for titles, numbers and
    /// initials. Follows Dynamic Type like `ShellFonts.font`; falls back to the system face if the font did not load.
    /// Page titles (24 pt and up, bold) are heavy, as the shell's `ShellType.pageTitle` and hero title.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        manrope(size, size >= 24 && weight == .bold ? .heavy : weight, relativeTo: size >= 22 ? .title : .headline)
    }

    /// Manrope for running text, labels and buttons.
    static func body(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        manrope(size, weight, relativeTo: size <= 12.5 ? .caption : .body)
    }

    private static let manropeLoaded = UIFont(name: "Manrope", size: 12) != nil

    static func manrope(_ size: CGFloat, _ weight: Font.Weight, relativeTo style: Font.TextStyle) -> Font {
        manropeLoaded ? .custom("Manrope", size: size, relativeTo: style).weight(weight) : .system(size: size, weight: weight)
    }

    /// The ground: flat warm black.  `Ambient` adds the soft light of a cover's dominant hue.
    static var ambient: some View {
        ground.ignoresSafeArea()
    }

    static func card(_ content: some View) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                            .strokeBorder(line))
            )
    }

    /// The fallback cover colours, picked by the name's hash (`GameAppTheme.cs`, `NameColour`).
    static let coverColours: [UInt32] = [0x6B4BD8, 0xD8322F, 0xF2C230, 0x2FB6A0, 0xFF6FAE, 0x3D8BFF, 0xFF8A3D, 0x8BC34A]

    static func coverColour(for name: String) -> Color {
        var h: UInt32 = 5381
        for u in name.unicodeScalars { h = (h &* 33) &+ u.value }
        return Color(hex: coverColours[Int(h % UInt32(coverColours.count))])
    }

    /// First letters of the first two words, skipping the small ones (`Initials`).
    static func initials(_ name: String) -> String {
        let skip: Set<String> = ["the", "of", "de", "la", "le", "les", "et", "du", "a", "an", "&", "and"]
        let words = name.split(separator: " ").filter { !skip.contains($0.lowercased()) }
        let picked = (words.isEmpty ? name.split(separator: " ") : words).prefix(2)
        return picked.compactMap { $0.first.map { String($0) } }.joined().uppercased()
    }
}

private struct GameAccentKey: EnvironmentKey { static let defaultValue: Color = Theme.accent }
private struct GameOnAccentKey: EnvironmentKey { static let defaultValue: Color = Theme.onAccent }

extension EnvironmentValues {
    /// Per-game accent hue injected by `GameSheet`, `ExportSheet`, and `PlayerSheets`.
    var gameAccent: Color {
        get { self[GameAccentKey.self] }
        set { self[GameAccentKey.self] = newValue }
    }
    var gameOnAccent: Color {
        get { self[GameOnAccentKey.self] }
        set { self[GameOnAccentKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

extension Font {
    /// Display face (Manrope, as NX2Apple) for titles, initials and numbers.
    static func hyper(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Theme.display(size, weight)
    }
}

/// A small status pill: a dot in the tone colour and a word.
struct StatusPill: View {
    let text: Text
    let tint: Color
    var symbol: String?

    init(text: Text, tint: Color, symbol: String? = nil) { self.text = text; self.tint = tint; self.symbol = symbol }
    /// A literal is a localization key (extracted, translated).
    init(text: LocalizedStringKey, tint: Color, symbol: String? = nil) { self.init(text: Text(text), tint: tint, symbol: symbol) }
    /// A `String` variable is final text (data, or already localized with `String(localized:)`): shown as is.
    @_disfavoredOverload init<S: StringProtocol>(text: S, tint: Color, symbol: String? = nil) { self.init(text: Text(verbatim: String(text)), tint: tint, symbol: symbol) }

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            text.font(.hyper(11, .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.25)))
    }
}

/// The state pill on a cover: black 62 %, a dot in the tone colour, ivory text.
struct CoverPill: View {
    let text: Text
    let tone: Color

    init(text: Text, tone: Color) { self.text = text; self.tone = tone }
    init(text: LocalizedStringKey, tone: Color) { self.init(text: Text(text), tone: tone) }
    @_disfavoredOverload init<S: StringProtocol>(text: S, tone: Color) { self.init(text: Text(verbatim: String(text)), tone: tone) }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tone).frame(width: 7, height: 7)
            text.font(Theme.body(13, .semibold)).foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.62)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
    }
}

/// Primary / secondary capsule button of the reference app: amber with black words, or raised with a
/// hairline.  `height` 54 in the carousel, 52 in the sheet, 36 in a grid card, 32 in a row.
struct CapsuleButton: View {
    enum Kind { case primary, secondary, destructive }
    let title: Text
    var symbol: String?
    var kind: Kind = .primary
    var height: CGFloat = 52
    var font: CGFloat = 16
    var enabled = true
    var expand = true
    let action: () -> Void

    init(title: Text, symbol: String? = nil, kind: Kind = .primary, height: CGFloat = 52, font: CGFloat = 16,
         enabled: Bool = true, expand: Bool = true, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.kind = kind; self.height = height; self.font = font
        self.enabled = enabled; self.expand = expand; self.action = action
    }
    /// A literal (or a ternary of literals) is a localization key.
    init(title: LocalizedStringKey, symbol: String? = nil, kind: Kind = .primary, height: CGFloat = 52, font: CGFloat = 16,
         enabled: Bool = true, expand: Bool = true, action: @escaping () -> Void) {
        self.init(title: Text(title), symbol: symbol, kind: kind, height: height, font: font, enabled: enabled, expand: expand, action: action)
    }
    /// A `String` variable is final text: shown as is.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, symbol: String? = nil, kind: Kind = .primary, height: CGFloat = 52, font: CGFloat = 16,
                            enabled: Bool = true, expand: Bool = true, action: @escaping () -> Void) {
        self.init(title: Text(verbatim: String(title)), symbol: symbol, kind: kind, height: height, font: font, enabled: enabled, expand: expand, action: action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).font(.system(size: font - 2, weight: .semibold)) }
                title.font(Theme.body(font, kind == .primary ? .bold : .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 18)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(kind == .primary ? Color.clear : Color.white.opacity(0.10)))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(ShellPressStyle())
        .disabled(!enabled)
    }

    /// Primary: the shell's cream Play pill. Secondary: white 0.055 with a 0.10 hairline (`ShellButtonStyle`).
    private var fill: Color { kind == .primary ? Theme.cream : Color.white.opacity(0.055) }
    private var foreground: Color {
        switch kind {
        case .primary: Theme.onAccent
        case .secondary: Theme.text
        case .destructive: Theme.error
        }
    }
}

/// A round icon button (44 by default).
struct RoundIconButton: View {
    let symbol: String
    var size: CGFloat = 44
    var filled = false
    /// The VoiceOver name of the button: a literal is a localization key.
    var label: LocalizedStringKey = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(filled ? Theme.onAccent : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? Theme.cream : Color.white.opacity(0.10)))
                .overlay(Circle().strokeBorder(Color.white.opacity(filled ? 0 : 0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(ShellPressStyle())
        .accessibilityLabel(label)
    }
}

/// An uppercase 11-pt section label with an optional count on the right.
struct SectionLabel: View {
    let title: Text
    var trailing: Text?

    init(title: Text, trailing: Text? = nil) { self.title = title; self.trailing = trailing }
    init(title: LocalizedStringKey, trailing: LocalizedStringKey? = nil) { self.init(title: Text(title), trailing: trailing.map { Text($0) }) }
    @_disfavoredOverload init<T: StringProtocol>(title: LocalizedStringKey, trailing: T?) { self.init(title: Text(title), trailing: trailing.map { Text(verbatim: String($0)) }) }

    var body: some View {
        HStack {
            // upper-cased for display only: the key stays « Réglages », not « RÉGLAGES »
            title.font(Theme.manrope(11.5, .semibold, relativeTo: .caption)).tracking(1.6)
                .foregroundStyle(Theme.cream.opacity(0.72)).textCase(.uppercase).accessibilityAddTraits(.isHeader)
            Spacer()
            if let trailing { trailing.font(Theme.body(12, .medium)).monospacedDigit().foregroundStyle(Color.white.opacity(0.60)) }
        }
    }
}

/// A row of a hairline-grouped card: title, optional value, chevron.
struct ListRow: View {
    let title: Text
    var value: Text?
    var valueTint: Color = Theme.muted
    var symbol: String?
    var chevron = true
    var caption: Text?

    init(title: Text, value: Text? = nil, valueTint: Color = Theme.muted, symbol: String? = nil, chevron: Bool = true, caption: Text? = nil) {
        self.title = title; self.value = value; self.valueTint = valueTint; self.symbol = symbol; self.chevron = chevron; self.caption = caption
    }
    /// Literals (and ternaries of literals) are localization keys.
    init(title: LocalizedStringKey, value: LocalizedStringKey? = nil, valueTint: Color = Theme.muted, symbol: String? = nil,
         chevron: Bool = true, caption: LocalizedStringKey? = nil) {
        self.init(title: Text(title), value: value.map { Text($0) }, valueTint: valueTint, symbol: symbol, chevron: chevron, caption: caption.map { Text($0) })
    }
    /// A literal title with a `String` value (a size, a name, a count already localized): the value is shown as is.
    @_disfavoredOverload
    init<V: StringProtocol>(title: LocalizedStringKey, value: V?, valueTint: Color = Theme.muted, symbol: String? = nil,
                            chevron: Bool = true, caption: LocalizedStringKey? = nil) {
        self.init(title: Text(title), value: value.map { Text(verbatim: String($0)) }, valueTint: valueTint, symbol: symbol, chevron: chevron, caption: caption.map { Text($0) })
    }
    /// A `String` title (a file name, a source's name), a literal value or none.
    @_disfavoredOverload
    init<T: StringProtocol>(title: T, value: LocalizedStringKey? = nil, valueTint: Color = Theme.muted, symbol: String? = nil,
                            chevron: Bool = true, caption: LocalizedStringKey? = nil) {
        self.init(title: Text(verbatim: String(title)), value: value.map { Text($0) }, valueTint: valueTint, symbol: symbol, chevron: chevron, caption: caption.map { Text($0) })
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 22)
            }
            if caption == nil, let value {
                // Title and value side by side when both fit on one line; otherwise the value goes UNDER the title.  Side by side at
                // any cost, the title (which keeps its line: « Ajouter une source » broke in two) left the value a sliver, and a short
                // value came out one letter per line (« aucune » beside « Ajouter mise à jour ou DLC… » on an iPhone 12 mini).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        titleText
                        Spacer(minLength: 8)
                        valueText(value).lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        titleText
                        valueText(value).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                // With a caption, the value sits on the TITLE's line when both fit there, else under the title; the caption always has the
                // row's whole width under them. A value beside the whole block kept its width (layoutPriority) and squeezed title and caption
                // into a column one word wide (« Fiche du jeu » beside « ce qui a été mesuré, en texte », iPhone 15 Pro, 2026-12-07).
                VStack(alignment: .leading, spacing: 2) {
                    if let value {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                titleText
                                Spacer(minLength: 8)
                                valueText(value).lineLimit(1)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                titleText
                                valueText(value).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        titleText
                    }
                    if let caption { caption.font(Theme.body(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if chevron { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim) }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var titleText: some View {
        title.font(Theme.body(16, .medium)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
    }

    private func valueText(_ value: Text) -> some View {
        value.font(Theme.body(14)).foregroundStyle(valueTint)
    }
}

/// Rows separated by hairlines, in one Surface card (« groupe » of the reference app).
struct GroupCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface)
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line)))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// The press feedback of the shell's buttons: a little dimmer and smaller while held.
struct ShellPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The shell's secondary button as a ButtonStyle (`ShellButtonStyle`): white 0.055, a 0.10 hairline, radius 9.
struct ShellButtonStyle: ButtonStyle {
    var fills = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.body(14, .semibold)).lineLimit(1)
            .padding(.horizontal, 14).frame(maxWidth: fills ? .infinity : nil, minHeight: 44)
            .foregroundStyle(destructive ? Theme.error : Theme.text)
            .background(Color.white.opacity(configuration.isPressed ? 0.13 : 0.055), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10)))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}

/// The shell's one primary action as a ButtonStyle (`PrimaryPillStyle`): a cream capsule with black bold type.
struct PrimaryPillStyle: ButtonStyle {
    var expands = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.manrope(17, .bold, relativeTo: .headline))
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 26).frame(minHeight: 50).frame(maxWidth: expands ? .infinity : nil)
            .foregroundStyle(.black)
            .background(Theme.cream, in: Capsule())
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
}

/// Compact `(i)` button that shows a dark popover with the title and concise explanation on tap.
struct InfoHintButton: View {
    let title: Text
    let message: Text
    @State private var open = false

    init(title: LocalizedStringKey, message: LocalizedStringKey) {
        self.title = Text(title)
        self.message = Text(message)
    }

    /// A `String` message is verbatim (already localized, or data).  Disfavored so that a literal `message:` is a key
    /// (`LocalizedStringKey`), as for `ListRow` and `Text`: without it every literal message was shown in French.
    @_disfavoredOverload
    init(title: LocalizedStringKey, message: String) {
        self.title = Text(title)
        self.message = Text(verbatim: message)
    }

    init(title: Text, message: Text) {
        self.title = title
        self.message = message
    }

    @Environment(\.gameAccent) private var gameAccent
    @Environment(\.gameOnAccent) private var gameOnAccent

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(gameAccent)
                    title
                        .font(Theme.display(16, .bold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { open = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Theme.raised))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer")
                }

                ScrollView {
                    message
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.text.opacity(0.88))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)

                CapsuleButton(title: "Compris", height: 42, font: 14) {
                    open = false
                }
            }
            .padding(20)
            .background(Theme.sheet.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .environment(\.gameAccent, gameAccent)
            .environment(\.gameOnAccent, gameOnAccent)
            .presentationDetents([.fraction(0.36), .medium])
            .presentationDragIndicator(.visible)
        }
    }
}

/// Decoded covers, ready to draw: `UIImage(data:)` in a view's body decoded the JPEG on the main thread at every render (a scrolling grid
/// redecoded every cover it showed). One decode per cover, downscaled to what a cover is shown at, decoded before it is drawn
/// (`preparingForDisplay`), kept in a bounded `NSCache`, emptied when a game starts (the game runs in this process).
enum CoverImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        // a decoded 900 px cover is about 3 MB: 48 MB held a dozen, so a scrolled grid decoded its covers again and again
        c.totalCostLimit = 160 << 20
        c.countLimit = 300
        return c
    }()
    /// The longest side a cover is decoded at, in pixels (the largest cover on screen is about 400 points on an iPad).
    static let maxPixels = 900

    /// A key for the bytes, without hashing all of them at every render: the size and samples spread over the whole buffer (two covers of the
    /// same size differ well before 256 samples).
    static func key(_ data: Data) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        let n = data.count
        let samples = min(n, 256)
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<samples {
                let idx = samples == n ? i : (i * (n - 1)) / max(1, samples - 1)
                h = (h ^ UInt64(base[idx])) &* 0x100000001b3
            }
        }
        return "\(n)-\(String(h, radix: 16))"
    }

    static func image(for data: Data) -> UIImage? {
        let k = key(data)
        return cached(key: k) ?? decodeAndStore(data, key: k)
    }

    /// The decoded cover if it is in the cache, else nil: never decodes (what a view may call while it is being drawn).
    static func cached(key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    /// Decodes and keeps the cover. ImageIO and `NSCache` are thread-safe: called off the main thread by `CoverView`.
    nonisolated static func decodeAndStore(_ data: Data, key: String) -> UIImage? {
        guard let decoded = decode(data) else { return nil }
        let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        cache.setObject(decoded, forKey: key as NSString, cost: cost)
        return decoded
    }

    static func removeAll() { cache.removeAllObjects() }

    nonisolated private static func decode(_ data: Data) -> UIImage? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) else { return UIImage(data: data) }
        let thumb: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb as CFDictionary) else { return UIImage(data: data) }
        let img = UIImage(cgImage: cg)
        return img.preparingForDisplay() ?? img
    }
}

/// A cover: the icon, else the name's colour with its initials; strictly clipped so square covers never leak corners.
struct CoverView: View {
    let name: String
    var icon: Data?
    var cloud = false
    var desaturateCloud = true
    var radius: CGFloat = 10
    var initialsSize: CGFloat = 26
    /// the cover decoded off the main thread, for the bytes whose key it carries (a scrolled grid never decodes while it draws)
    @State private var loaded: (key: String, image: UIImage)?

    private var iconKey: String? { icon.map { CoverImageCache.key($0) } }

    private func image(forKey k: String?) -> UIImage? {
        guard let k else { return nil }
        if let l = loaded, l.key == k { return l.image }
        return CoverImageCache.cached(key: k)
    }

    var body: some View {
        let k = iconKey
        let img = image(forKey: k)
        let shouldDesaturate = cloud && desaturateCloud
        Color.clear
            .background {
                if shouldDesaturate {
                    LinearGradient(colors: [Color(hex: 0x45454C), Color(hex: 0x26262C)], startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    Theme.coverColour(for: name)
                }
            }
            .overlay {
                if let img {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .saturation(shouldDesaturate ? 0 : 1)
                        .brightness(shouldDesaturate ? -0.08 : 0)
                        .opacity(shouldDesaturate ? 0.75 : 1)
                } else if icon == nil {
                    Text(Theme.initials(name))
                        .font(Theme.display(initialsSize, .heavy))
                        .foregroundStyle(Color.white.opacity(0.88))
                }
                // a cover still decoding shows its colour alone (no initials flashing before the picture)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .task(id: k) {
                guard let k, let data = icon, image(forKey: k) == nil else { return }
                let decoded = await Task.detached(priority: .userInitiated) { CoverImageCache.decodeAndStore(data, key: k) }.value
                if let decoded, !Task.isCancelled { loaded = (k, decoded) }
            }
    }
}

extension View {
    /// The dashed cream line marking an empty place or an item in progress (NX2Apple ShellStyle).
    func shellStitched(radius: CGFloat = 20) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
    }
}

func byteText(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.allowedUnits = [.useMB, .useGB, .useTB]
    f.countStyle = .file
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: n)
}

/// File size formatter that includes bytes/KB and never spells out zero ("0 ko", not "Zéro ko").
func fileByteText(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: n)
}
