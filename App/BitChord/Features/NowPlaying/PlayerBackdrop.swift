import BitChordCore
import Canvas
import SwiftUI
import Theming
import UIKit

// The pre-blurred cover behind the player, its lyrics and its queue, and the song's clip blurred
// behind full-screen lyrics. The other backgrounds are in PlayerBackgrounds.swift.

/// A vertical gradient from Theming's stops.
struct PlayerScrimGradient: View {
    let stops: [ThemeGradientStop]

    var body: some View {
        LinearGradient(stops: stops.map { Gradient.Stop(color: $0.color.color, location: $0.location) }, startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }
}

// MARK: - Full-cover blur

/// A full-surface, still-art backdrop for the surfaces that have no artwork edge to continue from:
/// the lyrics, the queue, and the landscape player. One copy of the cover cropped across the whole
/// surface and blurred in place, from a pre-blurred thumbnail Theming keeps.
struct PlayerArtworkBlurBackdrop: View {
    let url: URL?
    let palettes: ArtworkPaletteCache
    /// The black laid over it, top to bottom.
    let scrims: [ThemeGradientStop]

    @State private var image: UIImage?

    /// Starts on the cached blur when there is one, so a player reopened on the lyrics or the queue
    /// paints it on its first frame rather than the floor colour until the task runs.
    init(url: URL?, palettes: ArtworkPaletteCache, scrims: [ThemeGradientStop] = ArtworkBlur.scrimStops) {
        self.url = url
        self.palettes = palettes
        self.scrims = scrims
        let cached = url.flatMap(palettes.cachedBlurredArtwork(for:))?.makeCGImage()
        _image = State(initialValue: cached.map { UIImage(cgImage: $0) })
    }

    var body: some View {
        ArtworkMeshBackdropStyle.fallback.color
            .overlay { SmoothCover(image: image) }
            .overlay(PlayerScrimGradient(stops: scrims))
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url else {
                    // A track with no cover shows the floor, not the last track's.
                    image = nil
                    return
                }
                if let cached = palettes.cachedBlurredArtwork(for: url)?.makeCGImage() {
                    image = UIImage(cgImage: cached)
                    return
                }
                guard let pixels = await palettes.blurredArtwork(for: url, artPixels: ArtworkSize.player),
                      !Task.isCancelled, let made = pixels.makeCGImage() else { return }
                image = UIImage(cgImage: made)
            }
    }
}

/// Full-screen looping Canvas backdrop behind fullscreen lyrics with adjustable blur and contrast scrim.
struct PlayerCanvasBlurBackdrop: View {
    let canvas: CanvasArtwork
    let isPlaying: Bool
    var pausedForTransition = false
    var blurRadius: CGFloat

    @State private var rendered = false

    var body: some View {
        GeometryReader { proxy in
            PlayerCanvasView(
                canvas: canvas,
                isPlaying: isPlaying,
                pausedForTransition: pausedForTransition,
                contentMode: .fill,
                blurRadius: blurRadius,
                onRenderedChange: { rendered = $0 }
            )
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .overlay(PlayerScrimGradient(stops: ArtworkBlur.scrimStops))
            .opacity(rendered ? 1 : 0)
            .animation(.easeOut(duration: 0.36), value: rendered)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: canvas.url) {
            rendered = false
        }
    }
}
