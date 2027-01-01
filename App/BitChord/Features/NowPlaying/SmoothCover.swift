import BitChordCore
import SwiftUI
import UIKit

/// A filled picture that melts into the next one. The old picture stays whole underneath until the
/// new one has covered it: fading one out while the other fades in let the dark behind them show
/// halfway, which read as a blink at every song change.
struct SmoothCover: View {
    let image: UIImage?
    var duration: TimeInterval = 0.8

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var under: UIImage?
    @State private var over: UIImage?
    /// How much of ``over`` shows.
    @State private var reveal = 1.0

    init(image: UIImage?, duration: TimeInterval = 0.8) {
        self.image = image
        self.duration = duration
        _over = State(initialValue: image)
    }

    var body: some View {
        // Overlays of a flexible clear base, so a filled picture can't size the surface.
        Color.clear
            .overlay {
                if let under { Image(uiImage: under).resizable().interpolation(.medium).scaledToFill() }
            }
            .overlay {
                if let over { Image(uiImage: over).resizable().interpolation(.medium).scaledToFill().opacity(reveal) }
            }
            .clipped()
            .onChange(of: image.map(ObjectIdentifier.init)) { change() }
            .task(id: over.map(ObjectIdentifier.init)) {
                // The covered picture is let go once nothing of it shows.
                guard under != nil else { return }
                try? await Task.sleep(for: .seconds(duration + 0.1))
                if !Task.isCancelled { under = nil }
            }
    }

    private func change() {
        guard let image else {
            withAnimation(.easeOut(duration: 0.3)) {
                under = nil
                over = nil
            }
            return
        }
        under = over
        over = image
        guard under != nil || over != nil, !reduceMotion, !settings.reduceAnimation else {
            under = nil
            reveal = 1
            return
        }
        reveal = 0
        withAnimation(.easeInOut(duration: duration)) { reveal = 1 }
    }
}
