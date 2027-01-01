import AudioDSP
import BitChordCore
import SwiftUI
import UIKit

// What is drawn behind the player: the six styles picked from its three-dots menu (Background
// Style) or in Settings. Still is the blurred cover, darkened to the foot; Colors and Fluid drift in
// the cover's own colours (MovingBackdrops.swift); the Visualiser's pools swell with the beat; Fill
// puts the cover across the top of the screen (``PlayerHeroBanner``) over the colour it ends in, and
// Animated puts the song's clip there, or the cover as Fill does while the song has none.
//
// What they are made from is read off the cover once per song (CoverReading.swift). They move only
// while music plays with the player in front: paused, locked, in the background, on a hot phone or in
// Low Power Mode they stand still and cost nothing.

// MARK: - Colours

/// One colour read off a cover.
struct CoverTone: Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }
    var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
    var peak: Double { max(red, green, blue) }
    var saturation: Double { peak > 0 ? (peak - min(red, green, blue)) / peak : 0 }

    /// The same hue with its brightest channel at `peak`.
    func at(peak target: Double) -> CoverTone {
        guard peak > 0.01 else { return CoverTone(red: target * 0.5, green: target * 0.5, blue: target * 0.52) }
        let scale = target / peak
        return CoverTone(red: red * scale, green: green * scale, blue: blue * scale)
    }

    /// No brighter than `peak`, and no brighter to the eye than white text can sit on.
    func capped(peak limit: Double, luminance most: Double) -> CoverTone {
        var scale = peak > limit ? limit / peak : 1
        if luminance * scale > most { scale = most / luminance }
        return CoverTone(red: red * scale, green: green * scale, blue: blue * scale)
    }

    /// Away from grey by `amount` (1 leaves it).
    func saturated(_ amount: Double) -> CoverTone {
        let grey = luminance
        func push(_ value: Double) -> Double { min(1, max(0, grey + (value - grey) * amount)) }
        return CoverTone(red: push(red), green: push(green), blue: push(blue))
    }

    /// The same hue with another saturation and brightness.
    func hued(saturation target: Double, brightness: Double) -> CoverTone {
        let top = peak, rich = saturation
        guard top > 0, rich > 0 else { return CoverTone(red: brightness, green: brightness, blue: brightness) }
        let push = target / rich
        func part(_ value: Double) -> Double { brightness * (1 - (1 - value / top) * push) }
        return CoverTone(red: part(red), green: part(green), blue: part(blue))
    }

    func toward(_ next: CoverTone, _ share: Double) -> CoverTone {
        func part(_ from: Double, _ to: Double) -> Double { from + (to - from) * share }
        return CoverTone(red: part(red, next.red), green: part(green, next.green), blue: part(blue, next.blue))
    }

    func distance(to other: CoverTone) -> Double {
        let r = red - other.red, g = green - other.green, b = blue - other.blue
        return (r * r + g * g + b * b).squareRoot()
    }

    var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}

/// The few colours the Visualiser is made of, read once per cover from a thumbnail of it.
struct CoverColors: Hashable, Sendable {
    /// The colour most of the cover is.
    var main: CoverTone
    /// Its strongest colour.
    var vivid: CoverTone
    /// The next strongest that is plainly another colour.
    var second: CoverTone

    static let plain = CoverColors(
        main: CoverTone(red: 0.16, green: 0.16, blue: 0.18), vivid: CoverTone(red: 0.22, green: 0.22, blue: 0.26),
        second: CoverTone(red: 0.14, green: 0.15, blue: 0.2)
    )

    static func read(_ image: CGImage) -> CoverColors? {
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        struct Pool {
            var red = 0.0
            var green = 0.0
            var blue = 0.0
            var count = 0.0
            var tone: CoverTone { CoverTone(red: red / count, green: green / count, blue: blue / count) }
        }
        var pools: [Int: Pool] = [:]
        for y in 0..<side {
            for x in 0..<side {
                let at = (y * side + x) * 4
                let r = Double(bytes[at]) / 255, g = Double(bytes[at + 1]) / 255, b = Double(bytes[at + 2]) / 255
                let key = Int(r * 4.99) * 25 + Int(g * 4.99) * 5 + Int(b * 4.99)
                var pool = pools[key] ?? Pool()
                pool.red += r
                pool.green += g
                pool.blue += b
                pool.count += 1
                pools[key] = pool
            }
        }
        let total = Double(side * side)
        let ranked = pools.values.map { (tone: $0.tone, share: $0.count / total) }
        // Black borders and white paper are not what a cover looks like, unless they are all of it.
        func presence(_ tone: CoverTone, _ share: Double) -> Double {
            share * (0.25 + tone.saturation) * (tone.peak < 0.12 ? 0.2 : 1)
        }
        guard let main = ranked.max(by: { presence($0.tone, $0.share) < presence($1.tone, $1.share) })?.tone else { return nil }
        func strength(_ tone: CoverTone, _ share: Double) -> Double {
            tone.saturation * tone.peak * min(share, 0.12).squareRoot()
        }
        let strong = ranked.filter { $0.share >= 0.008 && $0.tone.peak > 0.18 }
        let vivid = strong.max(by: { strength($0.tone, $0.share) < strength($1.tone, $1.share) })?.tone ?? main
        // Judged as they will be drawn, at one brightness: a light blue and a dark blue are one colour.
        let second = strong.filter { $0.tone.at(peak: 0.8).distance(to: vivid.at(peak: 0.8)) > 0.28 }
            .max(by: { strength($0.tone, $0.share) < strength($1.tone, $1.share) })?.tone
            ?? (main.at(peak: 0.8).distance(to: vivid.at(peak: 0.8)) > 0.2 ? main : vivid.capped(peak: 0.45, luminance: 0.2))
        return CoverColors(main: main, vivid: vivid, second: second)
    }

    /// Part of the way (0…1) from these colours to `next`.
    func toward(_ next: CoverColors, _ share: Double) -> CoverColors {
        CoverColors(main: main.toward(next.main, share), vivid: vivid.toward(next.vivid, share),
                    second: second.toward(next.second, share))
    }
}

// MARK: - Beats

/// Where the player hears the bass from: whether to listen, and the newest beat.
struct BassBeatFeed {
    /// Turns the detector on while the background wants beats, off after.
    var listen: @MainActor (Bool) -> Void
    /// The newest beat, as `BassOnsetDetector.Event.packed`; 0 for none.
    var latest: @MainActor () -> UInt64
}

/// When a bass beat is worth drawing, and how it swells and fades.
enum BackgroundBeat {
    /// A beat older than this has already gone by; drawing it late would look like lag.
    static let freshMilliseconds: UInt64 = 150
    /// How often the player asks whether a beat has come.
    static let pollInterval = Duration.milliseconds(28)
    static let riseSeconds = 0.16
    static let fallSeconds = 0.9

    /// Whether `event` is a beat not yet drawn (`drawn` is the one that was) and still fresh.
    static func isNew(_ event: UInt64, after drawn: UInt64, nowMs: UInt64) -> Bool {
        event != 0 && event != drawn && nowMs - min(nowMs, event >> 8) <= freshMilliseconds
    }

    /// How far the swell rises, 0…1: a faint bass note under a quiet passage is not a thump.
    static func peak(of event: UInt64) -> Double {
        let strength = Double(event & 0xff) / 255
        return min(1, max(0, (strength - 0.3) / 0.7))
    }
}

/// One beat's rise and fall.
private struct BeatSwell {
    var began = Date.distantPast
    /// What was left of the beat before, so one on its heels doesn't jump.
    var from = 0.0
    var peak = 0.0

    func level(at date: Date) -> Double {
        let time = max(0, date.timeIntervalSince(began))
        if time < BackgroundBeat.riseSeconds {
            let t = time / BackgroundBeat.riseSeconds
            return from + (peak - from) * (1 - (1 - t) * (1 - t))
        }
        let t = min(1, (time - BackgroundBeat.riseSeconds) / BackgroundBeat.fallSeconds)
        return peak * (1 - t) * (1 - t)
    }
}

// MARK: - The moving pools

/// One soft pool of colour: where its middle is (as shares of the surface), how big (as a share of
/// the surface's height), how it is stretched and turned, and how strongly it shows.
struct ColourPool: Equatable {
    var x: Double
    var y: Double
    var radius: Double
    var stretch: Double = 1
    var turn: Double = 0
    var tone: CoverTone
    var opacity: Double
}

enum ColourPools {
    /// What lies under the pools, top to bottom.
    static func ground(_ colors: CoverColors) -> (top: CoverTone, bottom: CoverTone) {
        let base = colors.vivid.saturated(1.2)
        return (base.capped(peak: 0.36, luminance: 0.10), base.capped(peak: 0.22, luminance: 0.05))
    }

    /// A slow swing of `reach` either side of `middle`.
    private static func swing(_ middle: Double, _ reach: Double, _ angle: Double) -> Double {
        middle + reach * sin(angle)
    }

    /// The pools `time` seconds into playing, swollen by `beat` (0…1).
    static func at(_ colors: CoverColors, time: Double, beat: Double) -> [ColourPool] {
        flowing(colors, time: time * 0.22, beat: beat)
    }

    private static func flowing(_ colors: CoverColors, time t: Double, beat: Double) -> [ColourPool] {
        let strong = colors.vivid.saturated(1.3).capped(peak: 0.66, luminance: 0.17)
        let other = colors.second.saturated(1.25).capped(peak: 0.50, luminance: 0.14)
        let deep = colors.vivid.saturated(1.2).capped(peak: 0.16, luminance: 0.04)
        let grow = 1 + 0.34 * beat
        let lit = 0.85 + 0.10 * beat
        var pools: [ColourPool] = []
        pools.append(ColourPool(x: swing(0.14, 0.22, t * 0.9), y: swing(0.06, 0.10, t * 0.7), radius: 0.34 * grow,
                                stretch: 1.9, turn: t * 0.22, tone: other, opacity: lit))
        pools.append(ColourPool(x: swing(0.88, 0.18, t * 0.8), y: swing(0.14, 0.12, t * 0.6), radius: 0.36 * grow,
                                stretch: 1.7, turn: t * -0.18, tone: strong, opacity: lit))
        let middle = 0.42 + 0.40 * beat
        pools.append(ColourPool(x: swing(0.50, 0.32, t * 0.55), y: swing(0.55, 0.12, t * 0.8), radius: 0.24 * grow,
                                stretch: 2.2, turn: t * 0.25, tone: strong, opacity: middle))
        let side = 0.55 + 0.25 * beat
        pools.append(ColourPool(x: swing(0.95, 0.12, t * 0.7), y: swing(0.72, 0.12, t * 0.5), radius: 0.28 * grow,
                                stretch: 1.6, turn: t * -0.2, tone: other, opacity: side))
        pools.append(ColourPool(x: swing(0.18, 0.20, t * 0.6), y: swing(0.92, 0.06, t * 0.9), radius: 0.34,
                                stretch: 1.8, turn: t * 0.15, tone: deep, opacity: 0.9))
        return pools
    }
}

/// The Visualiser, moving while `moving`.
private struct ColourPoolsView: View {
    let colors: CoverColors
    let moving: Bool
    /// Nil hears no beats.
    var bass: BassBeatFeed?

    @State private var elapsed: TimeInterval = 20
    @State private var started: Date?
    @State private var swell = BeatSwell()
    @State private var beat: UInt64 = 0
    /// The last song's colours, which the new ones grow out of.
    @State private var previous: CoverColors?
    @State private var changedAt = Date.distantPast
    @State private var changing = false

    /// How long one song's colours take to become the next one's.
    private static let changeSeconds = 1.2

    private func shown(at date: Date) -> CoverColors {
        guard let previous else { return colors }
        let t = min(1, max(0, date.timeIntervalSince(changedAt) / Self.changeSeconds))
        return previous.toward(colors, t * t * (3 - 2 * t))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving && !changing)) { timeline in
            let time = elapsed + (started.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0)
            let level = swell.level(at: timeline.date)
            let tones = shown(at: timeline.date)
            Canvas(opaque: true) { context, size in
                Self.draw(tones, time: time, beat: level, in: context, size: size)
            }
        }
        .onChange(of: moving, initial: true) { _, active in
            let now = Date()
            if active {
                started = now
            } else if let started {
                elapsed += max(0, now.timeIntervalSince(started))
                self.started = nil
            }
        }
        .onChange(of: colors) { old, _ in
            let now = Date()
            // Skipped again halfway: from where the colours have got to.
            previous = previous.map { before in
                let t = min(1, max(0, now.timeIntervalSince(changedAt) / Self.changeSeconds))
                return before.toward(old, t * t * (3 - 2 * t))
            } ?? old
            changedAt = now
            changing = true
        }
        .task(id: changedAt) {
            guard changing else { return }
            try? await Task.sleep(for: .seconds(Self.changeSeconds + 0.1))
            guard !Task.isCancelled else { return }
            previous = nil
            changing = false
        }
        .task(id: listens) {
            beat = 0
            guard listens, let bass else { return }
            bass.listen(true)
            defer { bass.listen(false) }
            while !Task.isCancelled {
                let event = bass.latest()
                if BackgroundBeat.isNew(event, after: beat, nowMs: BassOnsetDetector.uptimeMilliseconds()) {
                    beat = event
                    let now = Date()
                    swell = BeatSwell(began: now, from: swell.level(at: now), peak: BackgroundBeat.peak(of: event))
                }
                do { try await Task.sleep(for: BackgroundBeat.pollInterval) } catch { return }
            }
        }
    }

    private var listens: Bool { bass != nil && moving }

    private static func draw(_ colors: CoverColors, time: Double, beat: Double,
                             in context: GraphicsContext, size: CGSize) {
        let ground = ColourPools.ground(colors)
        let whole = Path(CGRect(origin: .zero, size: size))
        context.fill(whole, with: .linearGradient(
            Gradient(colors: [ground.top.color, ground.bottom.color]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
        ))
        for pool in ColourPools.at(colors, time: time, beat: beat) {
            var drawing = context
            drawing.translateBy(x: pool.x * size.width, y: pool.y * size.height)
            drawing.rotate(by: .radians(pool.turn))
            drawing.scaleBy(x: pool.stretch, y: 1)
            let radius = pool.radius * size.height
            let tone = pool.tone.color
            // An S-curve of stops: a straight fade shows its edge as a ring.
            let fade = Gradient(stops: [
                .init(color: tone.opacity(pool.opacity), location: 0),
                .init(color: tone.opacity(pool.opacity * 0.82), location: 0.25),
                .init(color: tone.opacity(pool.opacity * 0.48), location: 0.5),
                .init(color: tone.opacity(pool.opacity * 0.16), location: 0.75),
                .init(color: tone.opacity(0), location: 1),
            ])
            drawing.fill(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
                         with: .radialGradient(fade, center: .zero, startRadius: 0, endRadius: radius))
        }
    }
}

// MARK: - The background

/// The picked style behind the player, its lyrics and its queue.
@MainActor
struct PlayerBackgroundView: View {
    /// How long one song's picture takes to become the next one's.
    static let crossfade: TimeInterval = 0.35

    let style: PlayerBackground
    let url: URL?
    let image: UIImage?
    /// The whole window, whose shape the blurred cover is cut to.
    let screen: CGSize
    /// The cover or the clip is across the top of the screen: the colour it ends in goes under it.
    let hero: Bool
    /// Behind the lyrics with their blur switched off: the cover itself, dimmed.
    var sharpCover = false
    let moving: Bool
    var bass: BassBeatFeed?
    /// What was made for the cover, and how long it took in milliseconds.
    var onMade: (CoverBackdrop, Int64) -> Void = { _, _ in }

    @State private var made: CoverBackdrop
    /// The style ``made`` is for: a newly picked one shows once it has something to show.
    @State private var madeStyle: PlayerBackground

    init(style: PlayerBackground, url: URL?, image: UIImage?, screen: CGSize, hero: Bool, sharpCover: Bool = false,
         moving: Bool, bass: BassBeatFeed? = nil, onMade: @escaping (CoverBackdrop, Int64) -> Void = { _, _ in }) {
        self.style = style
        self.url = url
        self.image = image
        self.screen = screen
        self.hero = hero
        self.sharpCover = sharpCover
        self.moving = moving
        self.bass = bass
        self.onMade = onMade
        let kept = url.flatMap { CoverBackdropStore.backdrop(CoverBackdropStore.Key(url: $0, style: style)) }
        _made = State(initialValue: kept ?? CoverBackdrop())
        _madeStyle = State(initialValue: style)
    }

    /// What the picked style comes down to on this surface.
    private enum Surface: Hashable { case blurred, sharp, ground, moving(PlayerBackground) }

    private var surface: Surface {
        if sharpCover { return .sharp }
        if hero, made.ground != nil { return .ground }
        return madeStyle.moves ? .moving(madeStyle) : .blurred
    }

    private struct Ask: Equatable {
        let cover: ObjectIdentifier?
        let style: PlayerBackground
    }

    var body: some View {
        ZStack {
            Color.black
            switch surface {
            case .blurred:
                SmoothCover(image: made.still, duration: Self.crossfade)
                    .transition(.opacity)
            case .sharp:
                sharp.transition(.opacity)
            case .ground:
                (made.ground?.color ?? Color.black)
                    .animation(.easeInOut(duration: Self.crossfade), value: made.ground)
                    .transition(.opacity)
            case .moving(let style):
                drifting(style).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: Self.crossfade), value: surface)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: Ask(cover: image.map(ObjectIdentifier.init), style: style)) { await make() }
    }

    @ViewBuilder
    private func drifting(_ style: PlayerBackground) -> some View {
        switch style {
        case .colors:
            if let flow = made.flow { FlowBackdrop(colors: flow, moving: moving).transition(.opacity) }
        case .fluid:
            if let fluid = made.fluid { FluidBackdrop(image: fluid, moving: moving).transition(.opacity) }
        case .visualiser:
            ColourPoolsView(colors: made.colors ?? .plain, moving: moving, bass: bass)
        case .still, .animated, .fill:
            EmptyView()
        }
    }

    private func make() async {
        guard let cover = image?.cgImage else { return }
        let style = self.style, screen = self.screen
        // The mini player's small cover stands in until the player's own has loaded: it is read too, so
        // the colours are there at once, but not kept.
        let whole = cover.width >= 300
        let key = url.map { CoverBackdropStore.Key(url: $0, style: style) }
        if let key, let kept = CoverBackdropStore.backdrop(key) {
            withAnimation(.easeInOut(duration: Self.crossfade)) {
                made = kept
                madeStyle = style
            }
            onMade(kept, 0)
            return
        }
        let started = ContinuousClock.now
        let fresh = await Task.detached(priority: .userInitiated) {
            CoverBackdrop.make(style, from: cover, screen: screen)
        }.value
        guard !Task.isCancelled else { return }
        if whole, let key { CoverBackdropStore.keep(fresh, for: key) }
        withAnimation(.easeInOut(duration: Self.crossfade)) {
            made = fresh
            madeStyle = style
        }
        if whole { onMade(fresh, TrackLog.ms(since: started)) }
    }

    private var sharp: some View {
        Color.black
            .overlay { SmoothCover(image: image, duration: Self.crossfade) }
            .overlay(Color.black.opacity(0.58))
            .clipped()
    }
}
