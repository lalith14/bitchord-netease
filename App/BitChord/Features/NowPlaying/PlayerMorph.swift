import BitChordCore
import SwiftUI
import UIKit

// The player opening out of the mini player and closing into it as one solid card: the card grows
// from the bar's own shape to the screen's, the cover, the name, the artist, play and next fly
// between their two places, the audio line turns into the quality badge, and everything else is
// squeezed up with the card and goes, the lowest first.
//
// The card, its corners and the cover's path are ported from PlayerMorph.x in PwEevee by codeboy2012
// and spoti.pw by skopevoj (release 0.21.1), GPL-3.0: https://github.com/codeboy2012/PwEevee,
// https://github.com/skopevoj/spoti.pw. The flying text and buttons and the melting background are
// this app's.
//
// Nothing is laid out again while it moves. The player keeps its full-screen layout and each piece
// is only moved, scaled and faded as it is drawn.

// MARK: - The two ends

/// The mini player as it stands on screen, in window points.
struct MiniBar: Equatable, Sendable {
    var rect: CGRect = .zero
    var cover: CGRect = .zero
    var coverCorner: CGFloat = 6
    var title: CGRect = .zero
    var artist: CGRect = .zero
    var play: CGRect = .zero
    var next: CGRect = .zero
    var badge: CGRect = .zero
    var titleSize: CGFloat = 14
    var artistSize: CGFloat = 12.5
    var playSize: CGFloat = 22
    var nextSize: CGFloat = 20
    /// Beside the tab bar's icons rather than above them: smaller, and without next.
    var inline = false
    /// How light the bar is, 0 black to 1 white, when it is one solid dark colour. Nil for glass and
    /// for a light bar, which the card fades in over instead.
    var shade: Double?

    /// The small bar says nothing about the sound: there the audio line only fades.
    var showsBadge: Bool { !inline && badge.width > 1 }
    /// Everything the card lands on has been placed.
    var complete: Bool { rect.width > 1 && cover.width > 1 && title.width > 0 && play.width > 1 }
}

/// Where the cover stands in the open player, in window points.
struct DockLanding: Equatable, Sendable {
    var rect: CGRect
    /// It runs across the top of the screen (Fill and Animated) rather than standing in its square.
    var hero: Bool
}

// MARK: - One frame

/// How one piece of the player is drawn this frame, against where it is laid out.
struct DockPlace: Equatable, Sendable {
    var offset: CGSize = .zero
    var scale: CGFloat = 1
    var anchor: UnitPoint = .center
    var opacity: Double = 1
    var blur: CGFloat = 0
}

/// The pieces that fly between the player and the mini player.
enum DockFlight: Sendable { case title, artist, play, next, audio }

/// The pieces that only belong to the player.
enum DockPiece: Sendable {
    /// A row or a button: squeezed up with the card.
    case row
    /// The lyrics or the queue: held by its top, and gone early.
    case panel
}

/// One frame of the card, as a value: `t` is 1 open and 0 on the mini player.
struct DockMorph: Equatable, Sendable {
    /// The corners of the phone's own screen.
    static let screenCorner: CGFloat = 55
    /// Never quite 0: a view at opacity 0 stops reporting where it is.
    static let least: Double = 1.0 / 255

    let t: CGFloat
    /// The window.
    let size: CGSize
    let bar: MiniBar
    let landing: DockLanding
    /// The colour Fill's picture ends in.
    let ground: CoverTone?
    /// Where the audio line stands in the open player.
    let audio: CGRect?

    let card: CGRect
    let corner: CGFloat
    /// The card's width as a share of the window's, which everything in it is drawn at.
    let scale: CGFloat
    /// The cover, in window points.
    let cover: CGRect

    init(t: CGFloat, size: CGSize, bar: MiniBar, landing: DockLanding, ground: CoverTone?, audio: CGRect?) {
        self.t = t
        self.size = size
        self.bar = bar
        self.landing = landing
        self.ground = ground
        self.audio = audio
        // The width lets go late, so the card stays nearly as wide as the phone for the first half.
        let grown = 1 - (1 - t) * (1 - t)
        let card = CGRect(
            x: Self.lerp(bar.rect.minX, 0, grown), y: Self.lerp(bar.rect.minY, 0, t),
            width: Self.lerp(bar.rect.width, size.width, grown), height: Self.lerp(bar.rect.height, size.height, t)
        )
        self.card = card
        let round = min(Self.lerp(bar.rect.height / 2, Self.screenCorner, min(1, t * 1.6)), card.height / 2)
        // The phone's own screen is round: the corners square off only over the last few points.
        corner = t > 0.985 ? round * (1 - t) / 0.015 : round
        scale = size.width > 0 ? card.width / size.width : 1
        cover = Self.place(landing.rect, hero: landing.hero, t: t, card: card, bar: bar, scale: scale)
    }

    static func lerp(_ from: CGFloat, _ to: CGFloat, _ share: CGFloat) -> CGFloat { from + (to - from) * share }

    /// 0 before `from`, 1 after `to`, eased between.
    static func ramp(_ from: CGFloat, _ to: CGFloat, _ value: CGFloat) -> CGFloat {
        let share = min(max((value - from) / (to - from), 0), 1)
        return share * share * (3 - 2 * share)
    }

    // MARK: The card

    /// The whole card's opacity. Over a solid bar it is there at once in the bar's own colour; over a
    /// glass one it comes up out of it. Nothing shows while the player still stands on the bar.
    var opacity: Double {
        guard t > 0 else { return Self.least }
        return bar.shade == nil ? max(Double(Self.ramp(0, 0.15, t)), Self.least) : 1
    }

    /// The card's colour: the bar's, then dark grey, then the colour the picture ends in.
    var fill: CoverTone {
        let grey = 27.0 / 255
        let shade = (bar.shade ?? grey) + (grey - (bar.shade ?? grey)) * Double(Self.ramp(0, 0.3, t))
        let plain = CoverTone(red: shade, green: shade, blue: shade)
        guard landing.hero, let ground else { return plain }
        return plain.toward(ground, Double(Self.ramp(0.24, 0.7, t)))
    }

    // MARK: The background

    /// The background melts away toward the cover. Under a picture across the top it is only the colour
    /// the card already has.
    var fieldOpacity: Double {
        max(Double(landing.hero ? Self.ramp(0.66, 0.9, t) : Self.ramp(0.24, 0.42, t)), Self.least)
    }

    /// Where the background still shows: the middle and the radius in window points, or nil while it
    /// fills the card.
    var melt: (centre: CGPoint, radius: CGFloat)? {
        guard t <= 0.82 else { return nil }
        let spread = Self.ramp(0.3, 0.8, t)
        return (CGPoint(x: cover.midX, y: cover.midY), cover.width * 0.62 + 1000 * spread * spread)
    }

    // MARK: The cover

    /// A cover at `open`, this frame.
    func place(_ open: CGRect, hero: Bool) -> CGRect {
        Self.place(open, hero: hero, t: t, card: card, bar: bar, scale: scale)
    }

    private static func place(_ open: CGRect, hero: Bool, t: CGFloat, card: CGRect, bar: MiniBar, scale: CGFloat) -> CGRect {
        let mini = bar.cover.offsetBy(dx: -bar.rect.minX, dy: -bar.rect.minY)
        guard hero else {
            return CGRect(
                x: card.minX + lerp(mini.minX, open.minX * scale, t), y: card.minY + lerp(mini.minY, open.minY, t),
                width: lerp(mini.width, open.width, t), height: lerp(mini.height, open.height, t)
            )
        }
        // As wide as the card for the first half, then drawn in to the small cover.
        let height = lerp(mini.height, open.height, pow(t, 1.22))
        let drawnIn = height * mini.width / max(mini.height, 1)
        let wide = lerp(mini.width, card.width, 1 - pow(1 - t, 2.6))
        let toCorner = ramp(0, 0.55, t)
        return CGRect(
            x: card.minX + lerp(mini.minX, 0, toCorner), y: card.minY + lerp(mini.minY, 0, toCorner),
            width: lerp(drawnIn, wide, ramp(0.28, 0.62, t)), height: height
        )
    }

    var heroCorner: CGFloat {
        Self.lerp(bar.coverCorner, 12, Self.ramp(0, 0.4, t)) * (1 - Self.ramp(0.45, 0.65, t))
    }
    /// How much of the picture's soft foot is there.
    var heroFoot: CGFloat { Self.ramp(0.34, 0.7, t) }
    /// How far its right edge melts into the card as it comes loose from it.
    var heroSide: CGFloat { Self.ramp(0.42, 0.56, t) * (1 - Self.ramp(0.93, 1, t)) }
    /// The plain cover over the melted one, so what lands is the mini player's own picture.
    var heroSharp: Double { Double(1 - Self.ramp(0.3, 0.65, t)) }
    /// The song's clip, which the mini player has none of.
    var clipOpacity: Double { max(Double(Self.ramp(0.3, 0.6, t)), Self.least) }

    // MARK: The pieces

    /// A piece that stays behind, laid out at `own`.
    func piece(_ kind: DockPiece, at own: CGRect) -> DockPlace {
        let top: CGFloat = 23
        switch kind {
        case .row:
            let y = Self.lerp(top, own.midY, t)
            // The lowest go first.
            let lag = 0.3 * own.midY / max(size.height, 1)
            return DockPlace(
                offset: CGSize(width: card.minX + own.midX * scale - own.midX, height: card.minY + y - own.midY),
                scale: scale, opacity: max(Double(Self.ramp(0.36 + lag, 0.52 + lag, t)), Self.least)
            )
        case .panel:
            let y = Self.lerp(top * 2, own.minY, t)
            return DockPlace(
                offset: CGSize(width: card.minX + own.midX * scale - own.midX, height: card.minY + y - own.minY),
                scale: scale, anchor: .top, opacity: max(Double(Self.ramp(0.5, 0.85, t)), Self.least)
            )
        }
    }

    /// The text's left edge inside the card: under the cover while that is big, beside it once the two
    /// are level.
    private func textX(open: CGFloat) -> CGFloat {
        let mini = bar.title.minX - bar.rect.minX
        let gap = bar.title.minX - bar.cover.maxX
        let beside = 1 - Self.ramp(0.2, 0.42, t)
        return Self.lerp(Self.lerp(mini, open * scale, t), cover.maxX - card.minX + gap, beside)
    }

    /// The middle of the audio line and of the badge it turns into, inside the card.
    private func audioMiddle(open: CGPoint) -> CGPoint {
        let badge = bar.showsBadge ? bar.badge : bar.artist
        let start = textX(open: NowPlayingLayout.gutter) + badge.width / 2
        return CGPoint(x: Self.lerp(start, open.x * scale, Self.ramp(0.36, 0.74, t)),
                       y: Self.lerp(badge.midY - bar.rect.minY, open.y, t))
    }

    /// A piece laid out at `own` and drawn in a font of `font` points, on its way to the mini player's.
    func flight(_ kind: DockFlight, from own: CGRect, font: CGFloat) -> DockPlace {
        func size(_ mini: CGFloat) -> CGFloat { Self.lerp(mini / max(font, 1), scale, t) }
        func y(_ mini: CGRect) -> CGFloat { card.minY + Self.lerp(mini.midY - bar.rect.minY, own.midY, t) - own.midY }
        switch kind {
        case .title:
            return DockPlace(offset: CGSize(width: card.minX + textX(open: own.minX) - own.minX, height: y(bar.title)),
                             scale: size(bar.titleSize), anchor: .leading)
        case .artist:
            // It moves over for the badge as that arrives.
            let room = (bar.artist.minX - bar.title.minX) * (1 - Self.ramp(0.2, 0.5, t))
            return DockPlace(offset: CGSize(width: card.minX + textX(open: own.minX) + room - own.minX, height: y(bar.artist)),
                             scale: size(bar.artistSize), anchor: .leading)
        case .play:
            let x = card.minX + Self.lerp(bar.play.midX - bar.rect.minX, own.midX * scale, t)
            return DockPlace(offset: CGSize(width: x - own.midX, height: y(bar.play)), scale: size(bar.playSize))
        case .next:
            // The small bar has no next: it goes just past play, and fades.
            let mini = bar.inline || bar.next.width < 1 ? bar.play.offsetBy(dx: 44, dy: 0) : bar.next
            let x = card.minX + Self.lerp(mini.midX - bar.rect.minX, own.midX * scale, t)
            return DockPlace(offset: CGSize(width: x - own.midX, height: y(mini)), scale: size(bar.nextSize),
                             opacity: bar.inline ? max(Double(Self.ramp(0.02, 0.3, t)), Self.least) : 1)
        case .audio:
            let middle = audioMiddle(open: CGPoint(x: own.midX, y: own.midY))
            let shown = Self.ramp(0.43, 0.56, t)
            return DockPlace(
                offset: CGSize(width: card.minX + middle.x - own.midX, height: card.minY + middle.y - own.midY),
                scale: Self.lerp(1, scale, t) * Self.lerp(0.72, 1, Self.ramp(0.3, 0.56, t)),
                opacity: max(Double(shown), Self.least), blur: (1 - shown) * 3
            )
        }
    }

    /// The badge the audio line turns into, in window points.
    var badge: (centre: CGPoint, scale: CGFloat, opacity: Double, blur: CGFloat) {
        let open = audio.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: size.width / 2, y: size.height * 0.78)
        let middle = audioMiddle(open: open)
        let gone = Self.ramp(0.3, 0.43, t)
        return (CGPoint(x: card.minX + middle.x, y: card.minY + middle.y),
                Self.lerp(1, scale, t) * Self.lerp(1, 1.25, Self.ramp(0.3, 0.56, t)), Double(1 - gone), gone * 3)
    }
}

// MARK: - Drawing it

extension View {
    /// The whole portrait player: cut to the card, over the card's colour. Applied once, outside
    /// everything the card holds.
    func dockCard() -> some View { modifier(DockCard()) }
    /// The background: shrinks with the card and melts toward the cover.
    func dockMelt() -> some View { modifier(DockMelt()) }
    /// A row or a button that only belongs to the player. Never one inside another.
    func dockPiece(_ kind: DockPiece = .row) -> some View { modifier(DockPieceMove(kind: kind)) }
    /// A piece the mini player has too, drawn in a font of `font` points.
    func dockFlight(_ kind: DockFlight, font: CGFloat) -> some View { modifier(DockFlightMove(kind: kind, font: font)) }
}

private struct DockCardShape: Shape {
    var card: CGRect?
    var corner: CGFloat

    func path(in rect: CGRect) -> Path {
        // At rest nothing is cut, not even what reaches past the edges.
        guard let card else { return Path(rect.insetBy(dx: -2000, dy: -2000)) }
        return Path(roundedRect: card, cornerRadius: max(corner, 0), style: .continuous)
    }
}

private struct DockCard: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let morph = router.dockFrame.morph
        content
            .background { (morph?.fill.color ?? Color.clear).ignoresSafeArea() }
            .clipShape(DockCardShape(card: morph?.card, corner: morph?.corner ?? 0))
            .opacity(morph?.opacity ?? 1)
    }
}

private struct DockMelt: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let morph = router.dockFrame.morph
        let size = morph?.size ?? .zero
        content
            .scaleEffect(x: morph?.scale ?? 1, y: size.height > 0 ? (morph?.card.height ?? size.height) / size.height : 1,
                         anchor: .topLeading)
            .offset(x: morph?.card.minX ?? 0, y: morph?.card.minY ?? 0)
            .opacity(morph?.fieldOpacity ?? 1)
            // Always masked, so the background keeps its identity as the card starts and stops.
            .mask { DockMeltMask(melt: morph?.melt) }
    }
}

private struct DockMeltMask: View {
    let melt: (centre: CGPoint, radius: CGFloat)?

    var body: some View {
        if let melt {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                RadialGradient(
                    colors: [.black, .clear],
                    center: UnitPoint(x: (melt.centre.x - frame.minX) / max(frame.width, 1),
                                      y: (melt.centre.y - frame.minY) / max(frame.height, 1)),
                    startRadius: melt.radius * 0.45, endRadius: melt.radius
                )
            }
        } else {
            Color.black.padding(-2000)
        }
    }
}

private struct DockPieceMove: ViewModifier {
    let kind: DockPiece
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let morph = router.dockFrame.morph
        let kind = self.kind
        content.visualEffect { view, proxy in
            let place = morph?.piece(kind, at: proxy.frame(in: .global)) ?? DockPlace()
            return view
                .scaleEffect(place.scale, anchor: place.anchor)
                .offset(place.offset)
                .opacity(place.opacity)
        }
    }
}

private struct DockFlightMove: ViewModifier {
    let kind: DockFlight
    let font: CGFloat
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let morph = router.dockFrame.morph
        let kind = self.kind
        let font = self.font
        let dock = router.nowPlaying
        content
            .visualEffect { view, proxy in
                let place = morph?.flight(kind, from: proxy.frame(in: .global), font: font) ?? DockPlace()
                return view
                    .blur(radius: place.blur)
                    .scaleEffect(place.scale, anchor: place.anchor)
                    .offset(place.offset)
                    .opacity(place.opacity)
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                if kind == .audio { dock.audioPlace = rect }
            }
    }
}

/// The cover as it is, over the one with its foot melted, while the picture across the top shrinks into
/// the mini player's small square.
struct DockSharpCover: View {
    let image: UIImage?
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let morph = router.dockFrame.morph, morph.heroSharp > 0 {
            SmoothCover(image: image).opacity(morph.heroSharp)
        }
    }
}

/// What the mini player has and the open player doesn't: the quality badge, and play and next while the
/// lyrics have put the controls away. Drawn only on the way, in window points.
struct DockStandIns: View {
    /// The player's own controls are not on screen to fly.
    let controlsAway: Bool
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    var body: some View {
        if let morph = router.dockFrame.morph {
            let badge = morph.badge
            let bar = morph.bar
            let shift = CGSize(width: morph.card.minX - bar.rect.minX, height: morph.card.minY - bar.rect.minY)
            ZStack {
                if bar.showsBadge {
                    MiniPlayerQuality()
                        .fixedSize()
                        .scaleEffect(badge.scale)
                        .blur(radius: badge.blur)
                        .opacity(badge.opacity)
                        .position(badge.centre)
                }
                if controlsAway {
                    let shown = 1 - DockMorph.ramp(0.02, 0.35, morph.t)
                    Group {
                        Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                            .font(.system(size: bar.playSize, weight: .semibold))
                            .position(x: bar.play.midX + shift.width, y: bar.play.midY + shift.height)
                        if !bar.inline, bar.next.width > 1 {
                            Image(systemName: AppSymbol.next)
                                .font(.system(size: bar.nextSize, weight: .semibold))
                                .position(x: bar.next.midX + shift.width, y: bar.next.midY + shift.height)
                        }
                    }
                    .opacity(Double(shown))
                }
            }
            .foregroundStyle(.white)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
