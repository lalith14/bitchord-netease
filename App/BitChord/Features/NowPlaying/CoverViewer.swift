import BitChordCore
import SwiftUI
import UIKit

/// The cover on its own: tapped in the player, it floats to the middle of a darkened screen, tilts
/// under the finger, and goes back with a pull down or the cross. The
/// music plays on, and a new song's cover takes its place.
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
    @State private var pull: CGFloat = 0
    /// What the drag under way does: across tilts, down pulls the cover away.
    @State private var pulling: Bool?

    private static let pullToClose: CGFloat = 110

    private var still: Bool { systemReduceMotion || settings.reduceAnimation }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = max(min(size.width - 48, size.height * 0.72 * aspect, 640), 1)
            let height = width / max(aspect, 0.1)
            let rest = CGPoint(x: size.width / 2, y: size.height / 2)
            let start = from.isEmpty || still ? rest : CGPoint(x: from.midX, y: from.midY)
            let gone = min(max(pull / 320, 0), 1)
            let place = shown ? rest : start
            ZStack {
                RadialGradient(colors: [Color(white: 0.17), Color(white: 0.02)], center: .center,
                               startRadius: 0, endRadius: max(size.width, size.height) * 0.48)
                    .opacity(shown ? 1 - 0.6 * gone : 0)
                cover(width: width, height: height)
                    .scaleEffect(shown ? 1 - 0.08 * gone : (from.isEmpty || still ? 1 : from.width / width))
                    .opacity(shown || !still ? 1 : 0)
                    .position(x: place.x, y: place.y + pull)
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
                .opacity(shown ? 1 - gone : 0)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(drag)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
        .onAppear {
            withAnimation(still ? .easeOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.84)) { shown = true }
        }
    }

    private func cover(width: CGFloat, height: CGFloat) -> some View {
        Color(white: 0.12)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .modifier(CoverTilt(drag: tilt))
            .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
            .accessibilityElement()
            .accessibilityLabel("Cover")
            .accessibilityAddTraits(.isImage)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard shown, !closing else { return }
                let move = value.translation
                if pulling == nil { pulling = move.height > abs(move.width) * 1.3 }
                if pulling == true {
                    pull = max(move.height, 0)
                } else if !still {
                    withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) {
                        // Past the full lean more travel does nothing, and must not wind the spring up.
                        let most: CGFloat = 170
                        let scale = min(1, most / max(hypot(move.width, move.height), 1))
                        tilt = CGSize(width: move.width * scale, height: move.height * scale)
                    }
                }
            }
            .onEnded { value in
                let wasPulling = pulling == true
                pulling = nil
                guard !closing else { return }
                if wasPulling, pull > Self.pullToClose || value.predictedEndTranslation.height > 300 {
                    close()
                } else {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) {
                        tilt = .zero
                        pull = 0
                    }
                }
            }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        Haptics.shared.play(.tap)
        withAnimation(.easeInOut(duration: 0.26)) {
            shown = false
            tilt = .zero
            pull = 0
        }
        Task {
            try? await Task.sleep(for: .milliseconds(270))
            onClose()
        }
    }
}

/// One lean toward the finger, never more than ``most`` whichever way it goes. Two turns on top of
/// each other, one sideways and one up and down, each drew its own perspective: near a corner they
/// added up and pulled that corner out of shape.
private struct CoverTilt: ViewModifier, Animatable {
    var drag: CGSize

    /// Degrees, and how near the eye is, as measured from Spotify's own cover.
    private static let most: CGFloat = 12
    private static let perspective: CGFloat = 0.48
    /// Points of travel that would reach ``most`` if the lean did not ease off on its way there.
    private static let reach: CGFloat = 96

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(drag.width, drag.height) }
        set { drag = CGSize(width: newValue.first, height: newValue.second) }
    }

    func body(content: Content) -> some View {
        let travel = hypot(drag.width, drag.height)
        let degrees = Self.most * tanh(travel / Self.reach)
        // Any axis will do for no lean at all.
        let axis: (x: CGFloat, y: CGFloat, z: CGFloat) = travel > 0.01
            ? (x: -drag.height / travel, y: drag.width / travel, z: 0) : (x: 0, y: 1, z: 0)
        content.rotation3DEffect(.degrees(Double(degrees)), axis: axis, perspective: Self.perspective)
    }
}
