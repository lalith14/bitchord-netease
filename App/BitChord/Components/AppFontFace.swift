import BitChordCore
import CoreText
import SwiftUI
import UIKit

// The app's typeface: Figtree (Erik Kennedy, SIL Open Font License; the licence travels beside the
// files), in place of San Francisco. The text styles below carry SwiftUI's own names on purpose: a
// member declared in this module wins over the imported one of the same type, so every
// `.font(.subheadline)` in the app is set in Figtree without naming it. Icons keep San Francisco:
// `Font.system(size:)` is left alone, and text at a fixed size asks for `Font.app(size:weight:)`.
// Tamil and every other script Figtree has no letters for fall back to the system's face by itself.

enum AppFontFace {
    /// Whether the files are in the bundle and registered. False leaves every font the system's.
    static let ready: Bool = {
        let faces = ["Regular", "Medium", "SemiBold", "Bold", "ExtraBold", "Black"]
        var missing: [String] = []
        for face in faces {
            let name = "Figtree-\(face)"
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
                missing.append(name)
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if UIFont(name: name, size: 12) == nil { missing.append(name) }
        }
        if missing.isEmpty {
            DebugLog.d("Font", "Figtree is set across the app (\(faces.count) weights)")
        } else {
            DebugLog.w("Font", "Figtree is not used, the system font shows instead: missing \(missing.joined(separator: ", "))")
        }
        return missing.isEmpty
    }()

    static func name(_ weight: Font.Weight) -> String {
        switch weight {
        case .medium: return "Figtree-Medium"
        case .semibold: return "Figtree-SemiBold"
        case .bold: return "Figtree-Bold"
        case .heavy: return "Figtree-ExtraBold"
        case .black: return "Figtree-Black"
        default: return "Figtree-Regular"
        }
    }

    /// The same face for text UIKit draws or measures (the lyrics, the segmented controls).
    static func uiFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        guard ready else { return system }
        let face: Font.Weight
        switch weight {
        case .medium: face = .medium
        case .semibold: face = .semibold
        case .bold: face = .bold
        case .heavy: face = .heavy
        case .black: face = .black
        default: face = .regular
        }
        return UIFont(name: name(face), size: size) ?? system
    }

    static func style(_ size: CGFloat, _ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        ready ? Font.custom(name(weight), size: size, relativeTo: style)
            : Font.system(style, design: .default, weight: weight)
    }

    /// The navigation bars' titles, which UIKit draws.
    @MainActor
    static func applyToBars() {
        guard ready else { return }
        let bar = UINavigationBar.appearance()
        bar.titleTextAttributes = [.font: uiFont(size: 17, weight: .semibold)]
        bar.largeTitleTextAttributes = [.font: uiFont(size: 34, weight: .bold)]
    }
}

extension Font {
    /// Text at a fixed size, as `Font.system(size:weight:)` sets it.
    static func app(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        AppFontFace.ready ? Font.custom(AppFontFace.name(weight), fixedSize: size) : Font.system(size: size, weight: weight)
    }

    static var largeTitle: Font { AppFontFace.style(34, .largeTitle) }
    static var title: Font { AppFontFace.style(28, .title) }
    static var title2: Font { AppFontFace.style(22, .title2) }
    static var title3: Font { AppFontFace.style(20, .title3) }
    static var headline: Font { AppFontFace.style(17, .headline, .semibold) }
    static var subheadline: Font { AppFontFace.style(15, .subheadline) }
    static var body: Font { AppFontFace.style(17, .body) }
    static var callout: Font { AppFontFace.style(16, .callout) }
    static var footnote: Font { AppFontFace.style(13, .footnote) }
    static var caption: Font { AppFontFace.style(12, .caption) }
    static var caption2: Font { AppFontFace.style(11, .caption2) }
}
