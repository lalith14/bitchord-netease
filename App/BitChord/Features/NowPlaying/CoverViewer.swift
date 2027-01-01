import BitChordCore
import SwiftUI
import UIKit

/// The cover on its own: tapped in the player, it floats to the middle of a darkened screen, tilts
/// under the finger with a light running over it, and goes back with a pull down or the cross. The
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
    /// Degrees about the upright and the level axis.
    @State private var tilt = CGSize.zero
    @State private var pull: CGFloat = 0
    /// What the drag under way does: across tilts, down pulls the cover away.
    @State private var pulling: Bool?

    private static let mostTilt: CGFloat = 20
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
        let lean = min(max(abs(tilt.width), abs(tilt.height)) / 12, 1)
        return Color(white: 0.12)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: width, height: height)
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.34),
                        .init(color: .white.opacity(0.34), location: 0.5),
                        .init(color: .clear, location: 0.66),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .frame(width: width * 2, height: height * 2)
                .offset(x: tilt.width / Self.mostTilt * width * 0.6, y: tilt.height / Self.mostTilt * height * 0.4)
                .opacity(lean)
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .rotation3DEffect(.degrees(Double(tilt.width)), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(Double(-tilt.height)), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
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
                    func held(_ points: CGFloat) -> CGFloat {
                        min(max(points / 8, -Self.mostTilt), Self.mostTilt)
                    }
                    withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) {
                        tilt = CGSize(width: held(move.width), height: held(move.height))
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
