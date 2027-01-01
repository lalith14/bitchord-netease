import SwiftUI
import UIKit

// The two backgrounds that drift: Colors (five soft discs of the cover's own colours) and Fluid
// (four turning copies of the blurred cover). Both are handed to the system to move, so nothing is
// drawn again while they do, and they are held still whenever the player asks.
//
// Ported, with every size, place and speed, from SGRFlow.m and SGRFluid.m in PwEevee by codeboy2012
// and spoti.pw by skopevoj (release 0.21.1), both GPL-3.0. See THIRD-PARTY-NOTICES.md.

/// The rate the system moves them at: 30 pictures a second is plenty for a drift this slow.
private let driftRate = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)

private func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

/// Keeps the time a background has spent moving, so it goes on from where it stood.
private struct DriftTime {
    private(set) var elapsed: CFTimeInterval = 0
    private var since: CFTimeInterval?

    mutating func run() { since = CACurrentMediaTime() }

    mutating func hold() {
        if let since { elapsed += CACurrentMediaTime() - since }
        since = nil
    }
}

// MARK: - Colors

struct FlowBackdrop: UIViewRepresentable {
    /// The four quarters' colours and the whole cover's, as ``CoverBackdrop/flow``.
    let colors: [CoverTone]
    let moving: Bool

    func makeUIView(context: Context) -> FlowView {
        let view = FlowView()
        view.show(colors, animated: false)
        view.moving = moving
        return view
    }

    func updateUIView(_ view: FlowView, context: Context) {
        view.show(colors, animated: view.window != nil)
        view.moving = moving
    }
}

final class FlowView: UIView {
    /// Where a disc rests (shares of the surface), its width as a share of the longer side, how far
    /// its loop reaches, how long a loop and a breath take, and which way round it goes.
    private struct Disc {
        let x: CGFloat
        let y: CGFloat
        let diameter: CGFloat
        let driftX: CGFloat
        let driftY: CGFloat
        let loop: CFTimeInterval
        let clockwise: Bool
        let breath: CFTimeInterval
    }

    private static let discs: [Disc] = [
        Disc(x: 0.22, y: 0.20, diameter: 0.80, driftX: 0.26, driftY: 0.10, loop: 29, clockwise: true, breath: 13),
        Disc(x: 0.80, y: 0.28, diameter: 0.75, driftX: 0.22, driftY: 0.12, loop: 37, clockwise: false, breath: 17),
        Disc(x: 0.20, y: 0.74, diameter: 0.78, driftX: 0.24, driftY: 0.11, loop: 31, clockwise: false, breath: 19),
        Disc(x: 0.78, y: 0.84, diameter: 0.80, driftX: 0.26, driftY: 0.09, loop: 41, clockwise: true, breath: 11),
        Disc(x: 0.50, y: 0.50, diameter: 0.75, driftX: 0.18, driftY: 0.14, loop: 53, clockwise: true, breath: 23),
    ]
    /// How long one song's colours take to become the next one's.
    private static let recolour: CFTimeInterval = 1.2

    private let base = CALayer()
    private let shade = CAGradientLayer()
    private let layers: [CAGradientLayer] = FlowView.discs.map { _ in CAGradientLayer() }
    private var laidOutFor = CGSize.zero
    private var shown: [CoverTone] = []
    private var time = DriftTime()

    var moving = false {
        didSet {
            guard moving != oldValue else { return }
            if moving { start() } else { stop() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .black
        layer.addSublayer(base)
        for disc in layers {
            disc.type = .radial
            disc.startPoint = CGPoint(x: 0.5, y: 0.5)
            disc.endPoint = CGPoint(x: 1, y: 1)
            disc.locations = [0, 0.45, 1]
            layer.addSublayer(disc)
        }
        // The whole cover's colour lies under the quarters', filling between them.
        if let whole = layers.last { layer.insertSublayer(whole, above: base) }
        shade.colors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.35).cgColor]
        shade.locations = [0.45, 1]
        layer.addSublayer(shade)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        withoutActions {
            base.frame = bounds
            shade.frame = bounds
        }
        guard size != laidOutFor, size.width >= 1, size.height >= 1 else { return }
        laidOutFor = size
        if moving { stop() }
        let side = max(size.width, size.height)
        withoutActions {
            for (disc, spec) in zip(layers, Self.discs) {
                let diameter = (side * spec.diameter).rounded()
                disc.transform = CATransform3DIdentity
                disc.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
                disc.position = CGPoint(x: size.width * spec.x, y: size.height * spec.y)
            }
        }
        if moving { start() }
    }

    /// Off screen the system drops the movement: it is put back when the view returns.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard moving, window != nil else { return }
        stop()
        start()
    }

    func show(_ colors: [CoverTone], animated: Bool) {
        guard colors.count == Self.discs.count, colors != shown, let whole = colors.last else { return }
        let blends = animated && !shown.isEmpty
        shown = colors
        let under = UIColor(red: whole.red * 0.55, green: whole.green * 0.55, blue: whole.blue * 0.55, alpha: 1).cgColor
        withoutActions {
            if blends { blend(base, "backgroundColor", from: base.presentation()?.backgroundColor ?? base.backgroundColor, to: under) }
            base.backgroundColor = under
            for (disc, tone) in zip(layers, colors) {
                let color = UIColor(red: tone.red, green: tone.green, blue: tone.blue, alpha: 1)
                let stops: [CGColor] = [color.cgColor, color.withAlphaComponent(0.55).cgColor, color.withAlphaComponent(0).cgColor]
                if blends { blend(disc, "colors", from: disc.presentation()?.colors ?? disc.colors, to: stops) }
                disc.colors = stops
            }
        }
    }

    private func blend(_ layer: CALayer, _ key: String, from: Any?, to: Any) {
        let blend = CABasicAnimation(keyPath: key)
        blend.fromValue = from
        blend.toValue = to
        blend.duration = Self.recolour
        blend.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(blend, forKey: key)
    }

    /// A disc's loop: an ellipse that passes through its resting place, starting there.
    private func path(_ spec: Disc) -> CGPath {
        let size = bounds.size
        let reachX = size.width * spec.driftX, reachY = size.height * spec.driftY
        let middle = CGPoint(x: size.width * spec.x + reachX, y: size.height * spec.y)
        let path = CGMutablePath()
        let turn: CGFloat = spec.clockwise ? -2 * .pi : 2 * .pi
        path.addArc(center: .zero, radius: 1, startAngle: .pi, endAngle: .pi + turn, clockwise: spec.clockwise,
                    transform: CGAffineTransform(a: reachX, b: 0, c: 0, d: reachY, tx: middle.x, ty: middle.y))
        return path
    }

    private func start() {
        guard bounds.width >= 1 else { return }
        time.run()
        for (disc, spec) in zip(layers, Self.discs) {
            let drift = CAKeyframeAnimation(keyPath: "position")
            drift.path = path(spec)
            drift.calculationMode = .paced
            drift.duration = spec.loop
            drift.repeatCount = .infinity
            drift.timeOffset = time.elapsed.truncatingRemainder(dividingBy: spec.loop)
            drift.preferredFrameRateRange = driftRate
            disc.add(drift, forKey: "drift")

            let breath = CABasicAnimation(keyPath: "transform.scale")
            breath.fromValue = 0.85
            breath.toValue = 1.18
            breath.duration = spec.breath
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breath.timeOffset = time.elapsed.truncatingRemainder(dividingBy: 2 * spec.breath)
            breath.preferredFrameRateRange = driftRate
            disc.add(breath, forKey: "breath")
        }
    }

    /// Every disc held where it is drawn now.
    private func stop() {
        time.hold()
        withoutActions {
            for disc in layers {
                if disc.animation(forKey: "drift") != nil, let now = disc.presentation() {
                    disc.position = now.position
                    disc.transform = now.transform
                }
                disc.removeAnimation(forKey: "drift")
                disc.removeAnimation(forKey: "breath")
            }
        }
    }
}

// MARK: - Fluid

struct FluidBackdrop: UIViewRepresentable {
    /// The small blurred cover, as ``CoverBackdrop/fluid``.
    let image: UIImage
    let moving: Bool

    func makeUIView(context: Context) -> FluidView {
        let view = FluidView()
        view.show(image, animated: false)
        view.moving = moving
        return view
    }

    func updateUIView(_ view: FluidView, context: Context) {
        view.show(image, animated: view.window != nil)
        view.moving = moving
    }
}

final class FluidView: UIView {
    /// A copy's side as a share of the longer side, its middle as shares of the surface, and how long
    /// one turn takes (negative turns the other way).
    private struct Copy {
        let side: CGFloat
        let x: CGFloat
        let y: CGFloat
        let turn: Double
    }

    private static let copies: [Copy] = [
        Copy(side: 2.2, x: 0.25, y: 0.20, turn: 46),
        Copy(side: 2.0, x: 0.80, y: 0.35, turn: -61),
        Copy(side: 2.4, x: 0.30, y: 0.75, turn: 73),
        Copy(side: 1.8, x: 0.70, y: 0.85, turn: -54),
    ]

    private let layers: [CALayer] = FluidView.copies.map { _ in CALayer() }
    private let shade = CAGradientLayer()
    private var laidOutFor = CGSize.zero
    private var shown: UIImage?
    private var time = DriftTime()

    var moving = false {
        didSet {
            guard moving != oldValue else { return }
            if moving { start() } else { stop() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .black
        for (index, copy) in layers.enumerated() {
            copy.contentsGravity = .resizeAspectFill
            copy.opacity = index == 0 ? 1 : 0.7
            layer.addSublayer(copy)
        }
        shade.colors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.55).cgColor]
        shade.locations = [0.45, 1]
        layer.addSublayer(shade)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        withoutActions { shade.frame = bounds }
        guard size != laidOutFor, size.width >= 1, size.height >= 1 else { return }
        laidOutFor = size
        let longer = max(size.width, size.height)
        withoutActions {
            for (copy, spec) in zip(layers, Self.copies) {
                let side = (longer * spec.side).rounded()
                copy.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                copy.position = CGPoint(x: size.width * spec.x, y: size.height * spec.y)
            }
        }
        if moving {
            stop()
            start()
        }
    }

    /// Off screen the system drops the movement: it is put back when the view returns.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard moving, window != nil else { return }
        stop()
        start()
    }

    func show(_ image: UIImage, animated: Bool) {
        guard image !== shown else { return }
        let fades = animated && shown != nil
        shown = image
        withoutActions {
            for copy in layers {
                if fades {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = PlayerBackgroundView.crossfade
                    copy.add(fade, forKey: "contents")
                }
                copy.contents = image.cgImage
            }
        }
    }

    private func start() {
        guard bounds.width >= 1 else { return }
        time.run()
        for (copy, spec) in zip(layers, Self.copies) {
            let length = abs(spec.turn)
            // The turn's offset carries the angle it stopped at, so the resting angle goes back to none.
            withoutActions { copy.transform = CATransform3DIdentity }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0.0
            turn.toValue = spec.turn > 0 ? 2 * Double.pi : -2 * Double.pi
            turn.duration = length
            turn.repeatCount = .infinity
            turn.timeOffset = time.elapsed.truncatingRemainder(dividingBy: length)
            turn.preferredFrameRateRange = driftRate
            copy.add(turn, forKey: "turn")
        }
    }

    /// Every copy held at the angle it is drawn at now.
    private func stop() {
        time.hold()
        withoutActions {
            for (copy, spec) in zip(layers, Self.copies) {
                let length = abs(spec.turn)
                let share = time.elapsed.truncatingRemainder(dividingBy: length) / length
                let angle = (spec.turn > 0 ? 1 : -1) * 2 * Double.pi * share
                copy.removeAnimation(forKey: "turn")
                copy.transform = CATransform3DMakeRotation(CGFloat(angle), 0, 0, 1)
            }
        }
    }
}
