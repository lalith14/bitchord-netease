import BitChordCore
import CoreImage
import SwiftUI
import UIKit

// What the player's backgrounds are made from, worked out once per cover and away from the main
// thread: Still's blurred picture, the five colours of Colors, Fluid's small blurred cover, and the
// colour and melting foot of Fill.
//
// The recipes and every number in them are ported from two GPL-3.0 projects, PwEevee by codeboy2012
// and spoti.pw by skopevoj (release 0.21.1), files SGRPalette.m, SGRFluid.m and SGRField.m. See
// THIRD-PARTY-NOTICES.md.

/// Light as the recipes measure it.
private enum Light {
    static func linear(_ value: Double) -> Double {
        guard value > 0.04045 else { return value / 12.92 }
        let base: Double = (value + 0.055) / 1.055
        return pow(base, 2.4)
    }

    static func encoded(_ value: Double) -> Double {
        guard value > 0.0031308 else { return value * 12.92 }
        let raised: Double = pow(value, 1.0 / 2.4)
        return 1.055 * raised - 0.055
    }

    static func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    static func unit(_ value: Double) -> Double { min(1, max(0, value)) }
}

/// The pieces of the backgrounds made from one cover. Only what the picked style shows is made.
struct CoverBackdrop: @unchecked Sendable {
    /// Still: the finished picture, dimmed and darkened to the foot.
    var still: UIImage?
    /// Colors: the strongest colour of each quarter (top left, top right, bottom left, bottom right)
    /// and of the whole cover.
    var flow: [CoverTone]?
    /// Fluid: the small blurred cover its four turning copies are drawn from.
    var fluid: UIImage?
    /// Fill and Animated: the colour the picture ends in.
    var ground: CoverTone?
    /// The Visualiser's colours.
    var colors: CoverColors?

    /// What `style` shows, with what stands behind its lyrics and its queue.
    static func make(_ style: PlayerBackground, from cover: CGImage, screen: CGSize) -> CoverBackdrop {
        var made = CoverBackdrop()
        switch style {
        case .still:
            made.still = still(cover, screen: screen)
        case .colors:
            made.flow = flow(cover)
        case .fluid:
            made.fluid = fluid(cover)
        case .visualiser:
            made.colors = CoverColors.read(cover)
        case .animated, .fill:
            made.ground = ground(cover)
            made.still = still(cover, screen: screen)
        }
        return made
    }

    /// The colours in it, for the log.
    var summary: String {
        var parts: [String] = []
        if let flow, flow.count == 5 {
            parts.append("quarters \(flow[0].hex) \(flow[1].hex) \(flow[2].hex) \(flow[3].hex), whole cover \(flow[4].hex)")
        }
        if let ground { parts.append("ends in \(ground.hex)") }
        if let colors { parts.append("main \(colors.main.hex), strongest \(colors.vivid.hex), second \(colors.second.hex)") }
        if still != nil { parts.append("blurred cover") }
        if fluid != nil { parts.append("blurred cover in four turning copies") }
        return parts.isEmpty ? "nothing could be read" : parts.joined(separator: ", ")
    }

    // MARK: Bitmaps

    /// The cover is shrunk to this square before its colours are read.
    private static let sample = 64

    private static let space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Blurs on the values as stored, as Still and Fill do.
    private static let plainContext = CIContext(options: [
        .cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
    ])

    /// Blurs in linear light, as Fluid does.
    private static let lightContext = CIContext(options: [.cacheIntermediates: false])

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// `image` cropped to fill a `width` by `height` bitmap.
    private static func filling(_ image: CGImage, _ width: Int, _ height: Int) -> CGImage? {
        guard let context = bitmap(width, height), image.width > 0, image.height > 0 else { return nil }
        let scale = max(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2,
                                       width: size.width, height: size.height))
        return context.makeImage()
    }

    private static func blurred(_ image: CGImage, _ width: Int, _ height: Int, sigma: Double) -> CGImage? {
        guard let small = filling(image, width, height) else { return nil }
        let input = CIImage(cgImage: small)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: sigma)
        return plainContext.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: space)
    }

    /// Runs `body` over an image's pixels, top row first, and gives back the changed image.
    private static func edited(_ image: CGImage, _ body: (UnsafeMutablePointer<UInt8>, Int, Int, Int) -> Void) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = bitmap(width, height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        body(data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height), width, height, context.bytesPerRow)
        return context.makeImage()
    }

    /// The cover as `sample` by `sample` pixels, four bytes each, top row first.
    private static func samples(_ image: CGImage) -> [UInt8]? {
        let side = sample
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? bytes : nil
    }

    // MARK: Colours

    /// The strongest colour of a part of the cover, in linear light: pixels are sorted into eight
    /// steps a channel, the richest bin wins, near black and near white counting for less.
    private static func dominant(_ bytes: [UInt8], columns: Range<Int>, rows: Range<Int>) -> (Double, Double, Double)? {
        var sums = [Double](repeating: 0, count: 512 * 3)
        var scores = [Double](repeating: 0, count: 512)
        var counts = [Double](repeating: 0, count: 512)
        for y in rows {
            for x in columns {
                let at = (y * sample + x) * 4
                guard bytes[at + 3] >= 128 else { continue }
                let r = Int(bytes[at]), g = Int(bytes[at + 1]), b = Int(bytes[at + 2])
                let bin = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5)
                let high = Double(max(r, max(g, b))) / 255, low = Double(min(r, min(g, b))) / 255
                let saturation = high > 0 ? (high - low) / high : 0
                let dark: Double = high < 0.12 ? 0.3 : 1
                let pale: Double = low > 0.88 ? 0.3 : 1
                scores[bin] += (0.25 + saturation) * dark * pale
                counts[bin] += 1
                sums[bin * 3] += Light.linear(Double(r) / 255)
                sums[bin * 3 + 1] += Light.linear(Double(g) / 255)
                sums[bin * 3 + 2] += Light.linear(Double(b) / 255)
            }
        }
        var best = 0
        for bin in 1..<512 where scores[bin] > scores[best] { best = bin }
        let count = counts[best]
        guard count > 0 else { return nil }
        return (sums[best * 3] / count, sums[best * 3 + 1] / count, sums[best * 3 + 2] / count)
    }

    /// The five colours Colors drifts in, in the order the discs are drawn from.
    private static func flow(_ cover: CGImage) -> [CoverTone]? {
        guard let bytes = samples(cover) else { return nil }
        let half = sample / 2, whole = sample
        let parts: [(Range<Int>, Range<Int>)] = [
            (0..<half, 0..<half), (half..<whole, 0..<half), (0..<half, half..<whole), (half..<whole, half..<whole),
            (0..<whole, 0..<whole),
        ]
        var tones: [CoverTone] = []
        for (columns, rows) in parts {
            guard let color = dominant(bytes, columns: columns, rows: rows) else { return nil }
            tones.append(flowTone(color))
        }
        return tones
    }

    /// Richer by a quarter, then held between a faint glow and what white text can sit on.
    private static func flowTone(_ color: (Double, Double, Double)) -> CoverTone {
        let plain = CoverTone(red: Light.encoded(color.0), green: Light.encoded(color.1), blue: Light.encoded(color.2))
        let rich = plain.hued(saturation: min(0.9, max(plain.saturation, plain.saturation * 1.25)), brightness: plain.peak)
        let r = Light.linear(rich.red), g = Light.linear(rich.green), b = Light.linear(rich.blue)
        let light = Light.luminance(r, g, b)
        var scale = 1.0
        if light > 0.13 { scale = 0.13 / light } else if light > 0, light < 0.03 { scale = min(4, 0.03 / light) }
        return CoverTone(red: Light.encoded(min(1, r * scale)), green: Light.encoded(min(1, g * scale)),
                         blue: Light.encoded(min(1, b * scale)))
    }

    /// What Still fades into: the cover's strongest colour, no lighter than white text allows, in
    /// OKLab so its hue holds.
    private static func field(_ cover: CGImage) -> CoverTone {
        guard let bytes = samples(cover), let color = dominant(bytes, columns: 0..<sample, rows: 0..<sample) else {
            return CoverTone(red: 0.07, green: 0.07, blue: 0.07)
        }
        let lightL: Double = 0.4122214708 * color.0 + 0.5363325363 * color.1 + 0.0514459929 * color.2
        let lightM: Double = 0.2119034982 * color.0 + 0.6806995451 * color.1 + 0.1073969566 * color.2
        let lightS: Double = 0.0883024619 * color.0 + 0.2817188376 * color.1 + 0.6299787005 * color.2
        let l: Double = cbrt(lightL)
        let m: Double = cbrt(lightM)
        let s: Double = cbrt(lightS)
        let measured: Double = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let lightness: Double = min(measured, 0.34)
        let a: Double = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let b: Double = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let hue: Double = atan2(b, a)
        let strength: Double = (a * a + b * b).squareRoot()
        var chroma: Double = min(strength * 1.3, 0.14)
        var linear = fromOklab(lightness, chroma * cos(hue), chroma * sin(hue))
        while !fits(linear), chroma > 0 {
            chroma = max(0, chroma - 0.004)
            linear = fromOklab(lightness, chroma * cos(hue), chroma * sin(hue))
        }
        return CoverTone(red: Light.encoded(Light.unit(linear.0)), green: Light.encoded(Light.unit(linear.1)),
                         blue: Light.encoded(Light.unit(linear.2)))
    }

    private static func fits(_ color: (Double, Double, Double)) -> Bool {
        let least = min(color.0, min(color.1, color.2)), most = max(color.0, max(color.1, color.2))
        return least >= -1e-6 && most <= 1 + 1e-6
    }

    private static func fromOklab(_ lightness: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let rootL: Double = lightness + 0.3963377774 * a + 0.2158037573 * b
        let rootM: Double = lightness - 0.1055613458 * a - 0.0638541728 * b
        let rootS: Double = lightness - 0.0894841775 * a - 1.2914855480 * b
        let l: Double = rootL * rootL * rootL
        let m: Double = rootM * rootM * rootM
        let s: Double = rootS * rootS * rootS
        let red: Double = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let green: Double = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let blue: Double = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return (red, green, blue)
    }

    /// What Fill ends in: the average of the cover's bottom five rows, darker.
    private static func ground(_ cover: CGImage) -> CoverTone? {
        guard let bytes = samples(cover) else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0, count = 0.0
        for y in (sample - 5)..<sample {
            for x in 8..<(sample - 8) {
                let at = (y * sample + x) * 4
                red += Double(bytes[at])
                green += Double(bytes[at + 1])
                blue += Double(bytes[at + 2])
                count += 255
            }
        }
        let average = CoverTone(red: red / count, green: green / count, blue: blue / count)
        let dimmed: Double = 0.9 * pow(average.peak, 1.6)
        return average.hued(saturation: min(average.saturation * 1.05, 1), brightness: min(0.42, max(0.03, dimmed)))
    }

    // MARK: Pictures

    /// The cover blurred over the whole screen: a quarter darker at the top, a little over half at
    /// 55 % of the way down, and from there fading through its own colour into black.
    private static func still(_ cover: CGImage, screen: CGSize) -> UIImage? {
        let width = 160
        let ratio = screen.width > 0 ? screen.height / screen.width : 2.17
        let height = max(1, min(400, Int((CGFloat(width) * ratio).rounded())))
        guard let soft = blurred(cover, width, height, sigma: 12) else { return nil }
        let base = field(cover)
        let tones = [base.red * 255, base.green * 255, base.blue * 255]
        let image = edited(soft) { pixels, width, height, stride in
            for y in 0..<height {
                let down = (Double(y) + 0.5) / Double(height)
                let dim = 0.25 + 0.30 * Light.unit(down / 0.55)
                let fade = Light.unit((down - 0.55) / 0.45)
                let picture = (1 - dim) * (1 - fade)
                let colour = fade * (1 - fade)
                for x in 0..<width {
                    let at = y * stride + x * 4
                    for channel in 0..<3 {
                        let value = Double(pixels[at + channel]) * picture + tones[channel] * colour
                        pixels[at + channel] = UInt8(min(255, max(0, value.rounded())))
                    }
                }
            }
        }
        return image.map { UIImage(cgImage: $0) }
    }

    /// The cover at 128 pixels, blurred, richer, and every pixel held to a light white text can sit on.
    private static func fluid(_ cover: CGImage) -> UIImage? {
        let source = CIImage(cgImage: cover)
        let longer = max(source.extent.width, source.extent.height)
        guard longer > 0 else { return nil }
        let input = source.transformed(by: CGAffineTransform(scaleX: 128 / longer, y: 128 / longer))
        let extent = input.extent
        let output = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10.0])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: -0.08])
            .cropped(to: extent)
        guard let soft = lightContext.createCGImage(output, from: extent) else { return nil }
        let image = edited(soft) { pixels, width, height, stride in
            for y in 0..<height {
                for x in 0..<width {
                    let at = y * stride + x * 4
                    let r = Light.linear(Double(pixels[at]) / 255), g = Light.linear(Double(pixels[at + 1]) / 255)
                    let b = Light.linear(Double(pixels[at + 2]) / 255)
                    let light = Light.luminance(r, g, b)
                    let scale = light > 0.07 ? 0.07 / light : 1
                    pixels[at] = UInt8(min(255, max(0, 255 * Light.encoded(r * scale))))
                    pixels[at + 1] = UInt8(min(255, max(0, 255 * Light.encoded(g * scale))))
                    pixels[at + 2] = UInt8(min(255, max(0, 255 * Light.encoded(b * scale))))
                    pixels[at + 3] = 255
                }
            }
        }
        return image.map { UIImage(cgImage: $0) }
    }

    /// The cover as Fill draws it: sharp down to three quarters, then four blurs, each stronger and
    /// starting lower, so it melts before it fades.
    static func melting(_ cover: CGImage) -> UIImage? {
        let width = cover.width, height = cover.height
        guard width > 0, height > 0, let context = bitmap(width, height) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(cover, in: whole)
        // The blurs are measured on a cover 640 pixels high.
        let small = CGSize(width: max(1, 640 * CGFloat(width) / CGFloat(height)), height: 640)
        let steps: [(from: Double, to: Double, sigma: Double)] = [
            (0.74, 0.84, 2.5), (0.79, 0.89, 6), (0.84, 0.94, 12), (0.89, 0.985, 22),
        ]
        for step in steps {
            guard let soft = blurred(cover, Int(small.width.rounded()), 640, sigma: step.sigma),
                  let mask = rising(from: step.from, to: step.to) else { continue }
            context.saveGState()
            context.clip(to: whole, mask: mask)
            context.interpolationQuality = .high
            context.draw(soft, in: whole)
            context.restoreGState()
        }
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    /// How much wider than the cover's longer side the picture ``glow(_:)`` gives back is drawn.
    static let glowSpread: CGFloat = 1.8

    /// The cover's own colours as light spilling out from behind it: a small copy, blurred, richer and
    /// brighter, fading to nothing at the edges. Made once per cover; nothing is blurred while it moves.
    static func glow(_ cover: CGImage) -> UIImage? {
        let canvas = 160, lit: CGFloat = 96
        let longer = CGFloat(max(cover.width, cover.height))
        guard longer > 0, let context = bitmap(canvas, canvas) else { return nil }
        let width = CGFloat(cover.width) / longer * lit, height = CGFloat(cover.height) / longer * lit
        context.interpolationQuality = .medium
        context.draw(cover, in: CGRect(x: (CGFloat(canvas) - width) / 2, y: (CGFloat(canvas) - height) / 2,
                                       width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        let input = CIImage(cgImage: small)
        let bright: CGFloat = 1.25
        let output = input.applyingGaussianBlur(sigma: 9)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.9])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: bright, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: bright, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: bright, w: 0),
            ])
            .applyingFilter("CIColorClamp")
        return plainContext.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: space)
            .map { UIImage(cgImage: $0) }
    }

    /// A grey strip that lets through nothing above `from` and everything below `to`.
    private static func rising(from: Double, to: Double) -> CGImage? {
        let width = 4, height = 640
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let t = Light.unit(((Double(y) + 0.5) / Double(height) - from) / (to - from))
            let value = UInt8((255 * t * t * (3 - 2 * t)).rounded())
            for x in 0..<width { bytes[y * width + x] = value }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The last few covers' backgrounds, so a player opened again has its background on its first frame.
@MainActor
enum CoverBackdropStore {
    struct Key: Hashable {
        let url: URL
        let style: PlayerBackground
    }

    private static let kept = 6
    private static var made: [Key: CoverBackdrop] = [:]
    private static var order: [Key] = []

    static func backdrop(_ key: Key) -> CoverBackdrop? { made[key] }

    static func keep(_ backdrop: CoverBackdrop, for key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        made[key] = backdrop
        while order.count > kept { made[order.removeFirst()] = nil }
    }
}
