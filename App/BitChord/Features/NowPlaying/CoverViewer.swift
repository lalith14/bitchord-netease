import BitChordCore
import SwiftUI
import UIKit

/// The cover on its own: tapped in the player, it floats to the middle of a darkened screen, tilts
/// under the finger with light passing over it as over glass and its own colours glowing behind it,
/// and goes back with the cross. The music plays on, and a new song's cover takes its place.
struct CoverViewer: View {
    let image: UIImage?
    /// Where the cover stands in the player, which it leaves from and goes back to.
    let from: CGRect
    let insets: EdgeInsets
    let aspect: CGFloat
    let onClose: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var shown = false
    @State private var closing = false
    /// How far the finger has gone, which the cover leans after.
    @State private var tilt = CGSize.zero
    /// The light's one crossing as the cover opens, 0 to 1.
    @State private var sweep: CGFloat = 0
    /// The cover's colours, blurred, as they shine out from behind it.
    @State private var glow: UIImage?

    private var still: Bool { systemReduceMotion || settings.reduceAnimation }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = max(min(size.width - 48, size.height * 0.72 * aspect, 640), 1)
            let height = width / max(aspect, 0.1)
            let rest = CGPoint(x: size.width / 2, y: size.height / 2)
            let start = from.isEmpty || still ? rest : CGPoint(x: from.midX, y: from.midY)
            let place = shown ? rest : start
            ZStack {
                RadialGradient(colors: [Color(white: 0.17), Color(white: 0.02)], center: .center,
                               startRadius: 0, endRadius: max(size.width, size.height) * 0.48)
                    .opacity(shown ? 1 : 0)
                cover(width: width, height: height)
                    .scaleEffect(shown ? 1 : (from.isEmpty || still ? 1 : from.width / width))
                    .opacity(shown || !still ? 1 : 0)
                    .position(x: place.x, y: place.y)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("coverViewer.close")
                .position(x: 36, y: insets.top + 24)
                .opacity(shown ? 1 : 0)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(drag)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
        .onAppear {
            withAnimation(still ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.84)) { shown = true }
            // Nothing leans or shines with Reduce Motion on.
            if !still { withAnimation(.linear(duration: 0.95).delay(0.15)) { sweep = 1 } }
            TrackLog.d("Player", "cover opened on its own: \(still ? "still, as Reduce Motion is on" : "tilts, with the glass shine and the glow")",
                       about: nil)
        }
        .task(id: image.map(ObjectIdentifier.init)) { await makeGlow() }
    }

    /// One blur per cover, away from the main thread. The last song's glow stays until this one's is made.
    private func makeGlow() async {
        guard let cover = image?.cgImage else { return }
        let started = ContinuousClock.now
        let made = await Task.detached(priority: .userInitiated) { CoverBackdrop.glow(cover) }.value
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.45)) { glow = made }
        TrackLog.d("Player", made == nil ? "the glow behind the cover could not be made"
            : "glow behind the cover made in \(TrackLog.ms(since: started)) ms", about: nil)
    }

    private func cover(width: CGFloat, height: CGFloat) -> some View {
        Color(white: 0.12)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: width, height: height)
            .modifier(GlassCover(drag: tilt, sweep: sweep, side: max(width, height), glow: glow, lit: shown))
            .accessibilityElement()
            .accessibilityLabel("Cover")
            .accessibilityAddTraits(.isImage)
    }

    /// Every way the finger goes leans the cover that way, down included: only the cross closes it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard shown, !closing, !still else { return }
                let move = value.translation
                withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) {
                    // Past the full lean more travel does nothing, and must not wind the spring up.
                    let most: CGFloat = 170
                    let scale = min(1, most / max(hypot(move.width, move.height), 1))
                    tilt = CGSize(width: move.width * scale, height: move.height * scale)
                }
            }
            .onEnded { _ in
                guard !closing else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) { tilt = .zero }
            }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        Haptics.shared.play(.tap)
        withAnimation(.easeInOut(duration: 0.26)) {
            shown = false
            tilt = .zero
        }
        Task {
            try? await Task.sleep(for: .milliseconds(270))
            onClose()
        }
    }
}

/// The cover as a pane of glass: one lean toward the finger, never more than ``most`` whichever way
/// it goes, a slanted band of light that slides across with it, a thin bright edge on the side turned
/// to the light, and its colours glowing behind it, brighter and away from the finger as it leans.
/// Flat and untouched it shows no band.
///
/// The lean is a single turn. Two on top of each other, one sideways and one up and down, each drew
/// its own perspective: near a corner they added up and pulled that corner out of shape.
private struct GlassCover: ViewModifier, Animatable {
    var drag: CGSize
    var sweep: CGFloat
    /// The cover's longer side.
    let side: CGFloat
    let glow: UIImage?
    /// Off while the cover leaves and returns to its place in the player.
    let lit: Bool

    /// Degrees, and how near the eye is, as measured from Spotify's own cover.
    private static let most: CGFloat = 12
    private static let perspective: CGFloat = 0.48
    /// Points of travel that would reach ``most`` if the lean did not ease off on its way there.
    private static let reach: CGFloat = 96

    /// A broad soft band with a narrow one behind it.
    private static let band: [Gradient.Stop] = [
        .init(color: .white.opacity(0), location: 0.405),
        .init(color: .white.opacity(0.10), location: 0.43),
        .init(color: .white.opacity(0.50), location: 0.47),
        .init(color: .white.opacity(0.58), location: 0.495),
        .init(color: .white.opacity(0.34), location: 0.52),
        .init(color: .white.opacity(0.05), location: 0.54),
        .init(color: .white.opacity(0), location: 0.55),
        .init(color: .white.opacity(0), location: 0.565),
        .init(color: .white.opacity(0.24), location: 0.573),
        .init(color: .white.opacity(0.24), location: 0.587),
        .init(color: .white.opacity(0), location: 0.595),
    ]

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(drag.width, drag.height), sweep) }
        set {
            drag = CGSize(width: newValue.first.first, height: newValue.first.second)
            sweep = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let travel = hypot(drag.width, drag.height)
        let lean = tanh(travel / Self.reach)
        // Which way it leans; any way will do for no lean at all.
        let toward = travel > 0.01 ? CGSize(width: drag.width / travel, height: drag.height / travel) : CGSize(width: 1, height: 0)
        let x = toward.width * lean, y = toward.height * lean
        let light = self.light(x: x, y: y, lean: lean)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .overlay { band(at: light.place, strength: light.strength) }
            .compositingGroup()
            .clipShape(shape)
            .overlay { shape.strokeBorder(edge(toward: toward, strength: light.strength), lineWidth: 1.6) }
            .shadow(color: .black.opacity(0.5), radius: 24, x: -x * 14, y: 14 - y * 10)
            .background { spill(x: x, y: y, lean: lean) }
            .rotation3DEffect(.degrees(Double(Self.most * lean)), axis: (x: -toward.height, y: toward.width, z: 0),
                              perspective: Self.perspective)
    }

    private func spill(x: CGFloat, y: CGFloat, lean: CGFloat) -> some View {
        let span = side * CoverBackdrop.glowSpread
        let strength = Double(0.62 + 0.38 * min(1, lean * 1.7))
        return ZStack {
            if let glow {
                Image(uiImage: glow)
                    .resizable()
                    .id(ObjectIdentifier(glow))
                    .transition(.opacity)
            }
        }
        .frame(width: span, height: span)
        .scaleEffect(1.02 + 0.07 * lean)
        .offset(x: -x * 26, y: 6 - y * 26)
        .opacity(strength)
        .opacity(lit ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Where the band is, in points from the middle, and how much of it shows: crossing once as the
    /// cover opens, then wherever the lean puts it.
    private func light(x: CGFloat, y: CGFloat, lean: CGFloat) -> (place: CGFloat, strength: Double) {
        let leaning = min(1, lean * 1.7)
        let follows = (x * 0.95 + y * 0.4) * 0.42 * side
        guard sweep > 0, sweep < 1 else { return (follows, Double(leaning)) }
        let eased = sweep * sweep * (3 - 2 * sweep)
        let crossing = (eased * 2 - 1) * 1.01 * side
        let passing = sin(.pi * sweep) * 0.9
        // A finger that is already tilting the cover takes the band over from the crossing.
        return (crossing + (follows - crossing) * leaning, Double(max(leaning, passing)))
    }

    private func band(at place: CGFloat, strength: Double) -> some View {
        LinearGradient(stops: Self.band, startPoint: UnitPoint(x: -0.1035, y: 0.2559), endPoint: UnitPoint(x: 1.1035, y: 0.7441))
            .frame(width: side * 2.2, height: side * 2.2)
            .offset(x: place)
            .opacity(strength)
            .blendMode(.screen)
            .allowsHitTesting(false)
    }

    private func edge(toward: CGSize, strength: Double) -> LinearGradient {
        // Faint all round at rest, so the side it is on can change without being seen to.
        let far = 0.12, near = 0.12 + 0.43 * strength
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(far), location: 0),
                .init(color: .white.opacity(far), location: 0.35),
                .init(color: .white.opacity(near), location: 1),
            ],
            startPoint: UnitPoint(x: 0.5 + toward.width * 0.5, y: 0.5 + toward.height * 0.5),
            endPoint: UnitPoint(x: 0.5 - toward.width * 0.5, y: 0.5 - toward.height * 0.5)
        )
    }
}
