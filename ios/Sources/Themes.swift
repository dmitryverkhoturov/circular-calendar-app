import CoreGraphics
import CoreText
import Foundation
import UIKit

// Port of Themes.kt. Colours are ARGB UInt32, exactly the Android values.

let WHITE: UInt32 = 0xFFFFFFFF
let BLACK: UInt32 = 0xFF000000
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func withAlpha(_ c: UInt32, _ a: Double) -> UInt32 {
    (c & 0x00FFFFFF) | (UInt32(clamp(a, 0, 1) * 255 + 0.5) << 24)
}
func mulAlpha(_ c: UInt32, _ k: Double) -> UInt32 { withAlpha(c, Double(c >> 24) / 255 * k) }
func channel(_ c: UInt32, _ sh: UInt32) -> Double { Double((c >> sh) & 0xFF) }

func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
    let k = clamp(t, 0, 1)
    func ch(_ sh: UInt32) -> UInt32 {
        let v = channel(a, sh) + (channel(b, sh) - channel(a, sh)) * k
        return UInt32(v.rounded()) << sh
    }
    return 0xFF000000 | ch(16) | ch(8) | ch(0)
}
func luminance(_ c: UInt32) -> Double { 0.299 * channel(c, 16) + 0.587 * channel(c, 8) + 0.114 * channel(c, 0) }

func cg(_ c: UInt32) -> CGColor {
    CGColor(srgbRed: channel(c, 16) / 255, green: channel(c, 8) / 255, blue: channel(c, 0) / 255, alpha: channel(c, 24) / 255)
}
func argb(_ c: CGColor) -> UInt32 {
    guard let s = c.converted(to: sRGB, intent: .defaultIntent, options: nil), let v = s.components, v.count >= 3 else { return WHITE }
    func ch(_ x: CGFloat) -> UInt32 { UInt32(clamp(Double(x), 0, 1) * 255 + 0.5) }
    return 0xFF000000 | (ch(v[0]) << 16) | (ch(v[1]) << 8) | ch(v[2])
}

func hue(_ c: UInt32) -> (h: Double, s: Double) {
    let r = channel(c, 16) / 255, g = channel(c, 8) / 255, b = channel(c, 0) / 255
    let mx = max(r, g, b), mn = min(r, g, b)
    if mx == mn { return (0, 0) }
    let l = (mx + mn) / 2, d = mx - mn
    let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
    var h: Double
    if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    h *= 60
    return (h, s * 100)
}

struct Backdrop {
    let name: String
    let bg0, bg1, surface: UInt32
    let ink, line: UInt32?
    let dark: Bool
}

let BACKDROPS: [Backdrop] = [
    Backdrop(name: tr("Cosmos", "Космос"), bg0: 0xFF211857, bg1: 0xFF0A0722, surface: 0xFF2C2163, ink: 0xFFF6F0FF, line: WHITE, dark: true),
    Backdrop(name: tr("Plum", "Слива"), bg0: 0xFF2B0F2C, bg1: 0xFF10050F, surface: 0xFF3A1638, ink: 0xFFFFEFF7, line: WHITE, dark: true),
    Backdrop(name: tr("Night", "Ночь"), bg0: 0xFF0D1017, bg1: 0xFF090B10, surface: 0xFF141B2E, ink: WHITE, line: WHITE, dark: true),
    Backdrop(name: tr("Coal", "Уголь"), bg0: 0xFF151515, bg1: 0xFF070707, surface: 0xFF1B1B1B, ink: WHITE, line: WHITE, dark: true),
    Backdrop(name: tr("Paper", "Бумага"), bg0: 0xFFF3EEE3, bg1: 0xFFE5DECE, surface: 0xFFEAE2D3, ink: nil, line: nil, dark: false),
    Backdrop(name: tr("Chalk", "Мел"), bg0: 0xFFF5F5F2, bg1: 0xFFE4E4E0, surface: 0xFFEEEEEA, ink: 0xFF141414, line: 0xFF141414, dark: false),
]

// ── Fonts ────────────────────────────────────────────────────────────────────

/// One text line, laid out at 100 units.
final class LineLayout {
    struct Glyph { let font: CTFont; let glyph: CGGlyph; let x: Double; let adv: Double }
    let line: CTLine
    let width: Double
    let glyphs: [Glyph]

    init(_ line: CTLine) {
        self.line = line
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
        var out: [Glyph] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let n = CTRunGetGlyphCount(run)
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let font = attrs[kCTFontAttributeName as String] as! CTFont
            var g = [CGGlyph](repeating: 0, count: n)
            var p = [CGPoint](repeating: .zero, count: n)
            var a = [CGSize](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(), &g)
            CTRunGetPositions(run, CFRange(), &p)
            CTRunGetAdvances(run, CFRange(), &a)
            for i in 0..<n { out.append(Glyph(font: font, glyph: g[i], x: p[i].x, adv: a[i].width)) }
        }
        glyphs = out
    }
}

/// A typeface at 100 units with a line cache; used from several threads.
final class Face {
    let font: CTFont
    /// Distance from the vertical centre of a line down to its baseline, share of the size.
    let centre: Double
    /// Real height of the digits, share of the size.
    let digitH: Double
    private var cache: [String: LineLayout] = [:]
    private let lock = NSLock()

    init(_ font: CTFont) {
        self.font = font
        centre = (CTFontGetAscent(font) - CTFontGetDescent(font)) / 200
        let digits = CTLineCreateWithAttributedString(Face.attributed("0123456789", font, 0))
        digitH = CTLineGetBoundsWithOptions(digits, .useGlyphPathBounds).height / 100
    }

    private static func attributed(_ s: String, _ font: CTFont, _ spacing: Double) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            NSAttributedString.Key(kCTKernAttributeName as String): spacing * 100,
        ])
    }

    func layout(_ s: String, spacing: Double = 0) -> LineLayout {
        let key = spacing == 0 ? s : "\(spacing)|\(s)"
        lock.lock()
        if let l = cache[key] { lock.unlock(); return l }
        lock.unlock()
        let l = LineLayout(CTLineCreateWithAttributedString(Face.attributed(s, font, spacing)))
        lock.lock()
        if cache.count > 4000 { cache.removeAll() }
        cache[key] = l
        lock.unlock()
        return l
    }

    func width(_ s: String, _ size: Double) -> Double { layout(s).width * size / 100 }
}

struct FontChoice {
    enum Source {
        case system(UIFont.Weight, UIFontDescriptor.SystemDesign)
        case condensed
        case file(String, Double?) // resource name, variable weight
    }
    let name: String
    let source: Source
    var caps = false
    var spacing = 0.0
}

let FONTS: [FontChoice] = [
    FontChoice(name: tr("Regular", "Обычный"), source: .system(.medium, .default)),
    FontChoice(name: tr("Bold", "Жирный"), source: .system(.black, .default)),
    FontChoice(name: tr("Condensed", "Узкий"), source: .condensed),
    FontChoice(name: tr("Caps", "Капсом"), source: .system(.light, .default), caps: true, spacing: 0.22),
    FontChoice(name: tr("Serif", "С засечками"), source: .system(.bold, .serif)),
    FontChoice(name: tr("Mono", "Моно"), source: .system(.bold, .monospaced)),
    FontChoice(name: tr("Rounded", "Округлый"), source: .system(.medium, .rounded)),
    FontChoice(name: "Nunito", source: .file("nunito", nil), spacing: 0.01),
    FontChoice(name: "Comfortaa", source: .file("Comfortaa[wght]", 700)),
    FontChoice(name: "Rubik", source: .file("rubik", nil)),
    FontChoice(name: "Unbounded", source: .file("unbounded", nil)),
    FontChoice(name: tr("Comfortaa caps", "Comfortaa капсом"), source: .file("Comfortaa[wght]", 700), caps: true, spacing: 0.18),
]

enum Faces {
    private static var cache: [Int: Face] = [:]
    private static let lock = NSLock()

    static func of(_ i: Int) -> Face {
        lock.lock(); defer { lock.unlock() }
        if let f = cache[i] { return f }
        let f = Face(load(FONTS[i].source))
        cache[i] = f
        return f
    }

    private static func load(_ s: FontChoice.Source) -> CTFont {
        switch s {
        case let .system(w, design):
            let base = UIFont.systemFont(ofSize: 100, weight: w)
            let d = base.fontDescriptor.withDesign(design) ?? base.fontDescriptor
            return UIFont(descriptor: d, size: 100) as CTFont
        case .condensed:
            return UIFont.systemFont(ofSize: 100, weight: .bold, width: .condensed) as CTFont
        case let .file(name, weight):
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf"),
                  let data = try? Data(contentsOf: url),
                  var d = CTFontManagerCreateFontDescriptorFromData(data as CFData)
            else { return UIFont.systemFont(ofSize: 100, weight: .medium) as CTFont }
            if let w = weight { // 0x77676874 = 'wght'
                d = CTFontDescriptorCreateCopyWithVariation(d, 0x77676874 as CFNumber, CGFloat(w))
            }
            return CTFontCreateWithFontDescriptor(d, 100, nil)
        }
    }
}

// ── Design ───────────────────────────────────────────────────────────────────

let PALETTE_NAMES = [tr("Calendar", "Календаря"), tr("Soft", "Мягкие"), tr("Shades", "Оттенки"), tr("Mono", "Монохром")]
let ARROW_NAMES = [tr("Warm", "Тёплая"), tr("Accent", "Главный"), tr("White", "Белая")]
private let SOFT_PALETTE: [UInt32] = [0xFFFF9F43, 0xFFFFD166, 0xFF9BE564, 0xFF2EC4B6, 0xFF5FA8FF, 0xFF9C7BFF, 0xFFFF6B9D, 0xFFFF6B5E]

struct Design: Codable, Equatable {
    var preset = "dusk"
    var accent: UInt32 = 0xFFA8287A
    var ring = true
    var hole = 0.30
    var grad = 0.10
    var holeLine = true
    var tint = 0.75
    var pastDim = 0.0
    var backdrop = 0
    var glow = 0.30
    var grain = 0.0
    var volume = 0.35
    var stars = false
    var rays = false
    var font = 0
    var palette = 1
    var arrow = 0
    var roundEvents = true
    var outline = 0.0
}

let PRESETS: [(name: String, design: Design)] = [
    (tr("Dusk", "Сумерки"), Design()),
    (tr("Cartoon", "Мульт"), Design(preset: "cartoon", glow: 0.55, grain: 0.22, volume: 0.6, stars: true, font: 7)),
    (tr("Paper", "Бумага"), Design(preset: "paper", hole: 0.46, grad: 0, holeLine: false, tint: 0.10, backdrop: 4, glow: 0,
                                  grain: 0.25, volume: 0, rays: true, font: 11, palette: 2, arrow: 1)),
    (tr("Plum", "Слива"), Design(preset: "plum", accent: 0xFFB8295F, hole: 0.42, grad: 0, tint: 0.9, backdrop: 1, glow: 0.8,
                                grain: 0.3, volume: 0.3, palette: 2, arrow: 2)),
    (tr("Ink", "Тушь"), Design(preset: "mono", accent: WHITE, grad: 0.15, tint: 0.07, backdrop: 3, glow: 0, grain: 0.12,
                              volume: 0, font: 10, palette: 3, arrow: 2, outline: 1)),
    (tr("Chalk", "Мел"), Design(preset: "monoLight", accent: 0xFF141414, grad: 0.15, tint: 0.05, backdrop: 5, glow: 0,
                               grain: 0.12, volume: 0, font: 10, palette: 3, arrow: 1, outline: 1)),
    (tr("Classic", "Классика"), Design(preset: "classic", accent: 0xFFD4A853, ring: false, hole: 0, grad: 1, holeLine: false,
                                      tint: 0.06, pastDim: 0.5, backdrop: 2, glow: 0, volume: 0, palette: 0, arrow: 1,
                                      roundEvents: false)),
]

/// Everything the renderer derives from Design.
final class Look {
    let d: Design
    let bd: Backdrop
    let dark: Bool
    let accent, ink, line, sectorFuture, sectorPast, ringColor, arrowColor, astroColor: UInt32
    let labelFuture, labelPast, dayNumFuture, dayNumPast: UInt32
    let holeR, ringWidth, tickAlpha, monthAlpha, seasonAlpha, eventPastAlpha: Double
    let font: FontChoice
    let face: Face

    init(_ d: Design) {
        self.d = d
        bd = BACKDROPS[clamp(d.backdrop, 0, BACKDROPS.count - 1)]
        dark = bd.dark
        accent = d.accent
        ink = bd.ink ?? mix(d.accent, 0xFF1A0610, 0.45)
        line = bd.line ?? mix(d.accent, 0xFF1A0610, 0.25)
        sectorFuture = mix(bd.surface, d.accent, d.tint * 0.62)
        sectorPast = mix(sectorFuture, bd.bg1, d.pastDim * 0.6)
        holeR = d.ring ? max(d.hole, 0.05) : 0
        ringColor = dark ? withAlpha(mix(d.accent, WHITE, 0.35), 0.95) : withAlpha(d.accent, 0.9)
        ringWidth = d.outline > 0 ? 2.6 + 1.6 * d.outline : (d.volume > 0 || d.glow > 0.3 ? 2.6 : 1.0)
        switch d.arrow {
        case 0: arrowColor = 0xFFFFB84D
        case 2: arrowColor = dark ? WHITE : 0xFF2A0D1C
        default: arrowColor = dark ? mix(d.accent, WHITE, 0.25) : d.accent
        }
        let fi = clamp(d.font, 0, FONTS.count - 1)
        font = FONTS[fi]
        face = Faces.of(fi)
        tickAlpha = dark ? 0.15 : 0.17
        monthAlpha = d.rays ? 0 : (dark ? 0.24 : 0.30)
        seasonAlpha = dark ? 0.70 : 0.55
        astroColor = dark ? 0xFF64C8C0 : 0xFF2A8F88
        labelFuture = withAlpha(ink, 0.92)
        labelPast = withAlpha(ink, d.pastDim > 0 ? 0.38 : 0.62)
        dayNumFuture = withAlpha(ink, 0.55)
        dayNumPast = withAlpha(ink, d.pastDim > 0 ? 0.25 : 0.40)
        eventPastAlpha = 1 - 0.55 * (0.35 + 0.65 * d.pastDim)
    }

    /// java.lang.String.hashCode — same shades as on Android.
    private static func hash(_ s: String, _ n: Int) -> Int {
        var h: Int32 = 0
        for u in s.utf16 { h = h &* 31 &+ Int32(u) }
        return floorMod(Int(h), n)
    }

    func eventColor(_ raw: UInt32, _ cal: String) -> UInt32 {
        switch d.palette {
        case 1: return Look.nearestSoft(raw)
        case 2:
            let t = [-0.25, 0, 0.2, -0.12, 0.32, 0.1][Look.hash(cal, 6)]
            if t < 0 { return mix(accent, BLACK, dark ? -t * 0.6 : -t) }
            return mix(accent, WHITE, dark ? t + 0.12 : t)
        case 3:
            let i = Look.hash(cal, 3)
            return dark ? mix(WHITE, BLACK, [0, 0.12, 0.24][i]) : mix(0xFF141414, WHITE, [0, 0.25, 0.45][i])
        default: return raw
        }
    }

    private static func nearestSoft(_ c: UInt32) -> UInt32 {
        let h = hue(c)
        if h.s < 12 { return mix(0xFFB8B2D6, c, 0.2) }
        func dist(_ p: UInt32) -> Double {
            let d = abs(hue(p).h - h.h)
            return d > 180 ? 360 - d : d
        }
        return SOFT_PALETTE.min { dist($0) < dist($1) }!
    }
}
