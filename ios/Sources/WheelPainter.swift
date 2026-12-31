import CoreGraphics
import CoreText
import Foundation

// Port of WheelRenderer.kt (drawWheel). Content units are device pixels at zoom 1.
// Everything is written relative to a local origin near the drawn area, in double.

struct WheelGeom {
    let cx, cy, maxR, outerR, innerR, unit, tipR, keepR: Double
    init(_ w: Double, _ h: Double) {
        cx = w / 2; cy = h / 2
        maxR = min(w, h) / 2
        outerR = maxR * 0.92
        innerR = maxR * 0.22
        unit = maxR / 360
        tipR = outerR + 14 * unit   // tip of the hand = Earth = 1 AU
        keepR = tipR + 6 * unit
    }
}

/// What is visible while recording.
struct Lod {
    var s = 1.0
    var originX = 0.0, originY = 0.0
    var rot = 0.0          // camera rotation used to decide label orientation
    var full = true
    var aLo = 0.0, aHi = 0.0
    var rMin = 0.0, rMax = 1e15
    var visR = 1e15
    var density = 2.0
}

/// Visible window for the screen rect [l,t,r,b] with the wheel centre at (ox, oy).
func computeLod(_ l: Double, _ t: Double, _ r: Double, _ b: Double, origin: (Double, Double), th: Double, s: Double,
                ox: Double, oy: Double, density: Double) -> Lod {
    let qx = clamp(ox, l, r), qy = clamp(oy, t, b)
    let inside = qx == ox && qy == oy
    let xs = [l, r, r, l], ys = [t, t, b, b]
    var rMax = 0.0
    for i in 0..<4 { rMax = max(rMax, hypot(xs[i] - ox, ys[i] - oy)) }
    var lod = Lod(s: s, originX: origin.0, originY: origin.1, rot: th)
    lod.rMax = rMax / s
    lod.visR = hypot(r - l, b - t) / 2 / s
    lod.density = density
    if inside { return lod }
    lod.full = false
    lod.rMin = hypot(qx - ox, qy - oy) / s
    let a0 = atan2(ys[0] - oy, xs[0] - ox)
    var aMin = a0, aMax = a0
    for i in 1..<4 {
        let a = a0 + wrapPi(atan2(ys[i] - oy, xs[i] - ox) - a0)
        aMin = min(aMin, a); aMax = max(aMax, a)
    }
    let pad = (aMax - aMin) * 0.02 + 1e-9
    lod.aLo = aMin - th - pad
    lod.aHi = aMax - th + pad
    return lod
}

// ── LOD tiers: ticks week/day/hour/minute/second, labels day/hour/minute/second ──
enum Tier {
    static let week = 0, day = 1, hour = 2, min = 3, sec = 4, label0 = 5, count = 9
}
let TIME_STEPS = [86400.0, 3600.0, 60.0, 1.0]

func fade(_ v: Double, _ lo: Double, _ hi: Double) -> Double { clamp((v - lo) / (hi - lo), 0, 1) }

func timeLabelFont(_ i: Int, _ outerR: Double, _ totalSec: Double) -> Double {
    (i == 0 ? 0.6 : 0.5) * 2 * .pi * outerR * TIME_STEPS[i] / totalSec
}
func timeLabelRows(_ outerR: Double, _ totalSec: Double, _ h: Double) -> [Double] {
    var rows: [Double] = []
    var edge = 0.6 * h * timeLabelFont(0, outerR, totalSec)
    for i in 0..<4 {
        let f = timeLabelFont(i, outerR, totalSec)
        if i > 0 { edge += 0.15 * h * timeLabelFont(i - 1, outerR, totalSec) + h * f }
        rows.append(outerR - edge - h * f / 2)
        edge += h * f
    }
    return rows
}
/// Outer edge of the event ribbons: right after the label ladder.
func eventBaseR(_ outerR: Double, _ totalSec: Double, _ h: Double) -> Double {
    timeLabelRows(outerR, totalSec, h)[3] - h * timeLabelFont(3, outerR, totalSec) / 2
        - 0.35 * h * timeLabelFont(0, outerR, totalSec)
}

func tierVis(_ i: Int, _ s: Double, _ outerR: Double, _ totalSec: Double) -> Double {
    let pps = 2 * .pi * outerR * s / totalSec
    switch i {
    case Tier.week: return fade(pps * 86400 * 7, 30, 60)
    case Tier.day, Tier.label0: return fade(pps * 86400, 25, 50)
    case Tier.hour: return fade(pps * 3600, 12, 25)
    case Tier.min: return fade(pps * 60, 10, 22)
    case Tier.sec: return fade(pps, 10, 22)
    default: return fade(timeLabelFont(i - Tier.label0, outerR, totalSec) * s, 6, 10)
    }
}

/// Cached layout of an event title.
final class TitleLayout {
    let bandW, arcLen, fs: Double
    let face: Face
    let dayPlus: Bool
    let lines: [String]
    init(bandW: Double, arcLen: Double, face: Face, dayPlus: Bool, fs: Double, lines: [String]) {
        self.bandW = bandW; self.arcLen = arcLen; self.face = face; self.dayPlus = dayPlus; self.fs = fs; self.lines = lines
    }
}

private let monthNames: [String] = {
    let f = DateFormatter()
    f.locale = Locale(identifier: Locale.preferredLanguages.first ?? "en")
    return f.standaloneMonthSymbols.map { $0.prefix(1).uppercased() + $0.dropFirst() }
}()

/// Skia blur radius → CoreGraphics blur (both in px).
let BLUR_K = 1.155

final class WheelPainter {
    private let main: CGContext
    private let tm: TimeMap
    private let st: WheelSettings
    private let lk: Look
    private let ds: Design
    private let events: EventIndex
    private let lod: Lod
    private let tiers: ((Int) -> CGContext)?
    private let sLo, sHi: Double
    private let g: WheelGeom
    private let s, unit, outerR, holeR, lx, ly, glowPx, winLen, nowFrac, totalSec: Double
    private let face: Face
    private let digitH: Double
    private var fLo = 0.0, fHi = 0.0
    private(set) var tierMask = 0

    /// tiers: separate contexts for LOD layers whose opacity follows the zoom every frame.
    init(_ ctx: CGContext, w: Double, h: Double, tm: TimeMap, settings: WheelSettings, look: Look, events: EventIndex,
         lod: Lod, tiers: ((Int) -> CGContext)? = nil, sLo: Double? = nil, sHi: Double? = nil) {
        main = ctx; self.tm = tm; st = settings; lk = look; ds = look.d; self.events = events; self.lod = lod; self.tiers = tiers
        s = lod.s
        self.sLo = sLo ?? lod.s; self.sHi = sHi ?? lod.s
        g = WheelGeom(w, h)
        unit = g.unit; outerR = g.outerR; holeR = look.holeR * g.outerR
        lx = g.cx - lod.originX; ly = g.cy - lod.originY
        glowPx = look.d.glow * 16 * lod.density / 2.75
        winLen = lod.aHi - lod.aLo
        nowFrac = tm.nowFrac; totalSec = tm.totalSec
        face = look.face; digitH = look.face.digitH
        fLo = nowFrac - 0.5; fHi = nowFrac + 0.5 - 1e-12
        if !lod.full {
            let f1 = tm.fracOfAngle(lod.aLo), f2 = tm.fracOfAngle(lod.aHi)
            fLo = min(f1, f2); fHi = max(f1, f2)
            let sh = (fLo - nowFrac + 0.5).rounded(.down)
            fLo -= sh; fHi -= sh
        }
    }

    // ── Visibility and geometry ──────────────────────────────────────────────

    /// The same step inside the canonical ±half-year window (decides its own year).
    private func canonK(_ k: Int, _ perYear: Int) -> Int {
        k - Int((Double(k) / Double(perYear) - (nowFrac - 0.5)).rounded(.down)) * perYear
    }
    private func visible(_ a: Double, _ b: Double) -> Bool {
        if lod.full { return true }
        for k in -2...2 where max(a, fLo + Double(k)) < min(b, fHi + Double(k)) { return true }
        return false
    }
    private func clip(_ a0: Double, _ a1: Double) -> (Double, Double)? {
        if lod.full { return (a0, a1) }
        let lo = min(a0, a1), hi = max(a0, a1)
        if hi - lo + winLen >= 2 * .pi { return (a0, a1) }
        let k0 = (((lo + hi) / 2 - (lod.aLo + lod.aHi) / 2) / (2 * .pi)).rounded()
        for dk in -1...1 {
            let sh = 2 * .pi * (k0 + Double(dk))
            let l = max(lo, lod.aLo + sh), h = min(hi, lod.aHi + sh)
            if l < h { return a0 <= a1 ? (l, h) : (h, l) }
        }
        return nil
    }
    private func pt(_ a: Double, _ r: Double) -> CGPoint { CGPoint(x: lx + cos(a) * r, y: ly + sin(a) * r) }

    /// Polyline arc with a screen-accurate step (sagitta ≤ 0.3 px).
    private func arc(_ path: CGMutablePath, _ r: Double, _ a0: Double, _ a1: Double, move: Bool) {
        let rs = r * s
        let step = rs > 2 ? sqrt(2.4 / rs) : 0.6
        let n = Int(clamp((abs(a1 - a0) / step).rounded(.up), 1, 4096))
        for i in 0...n {
            let p = pt(a0 + (a1 - a0) * Double(i) / Double(n), r)
            if i == 0 && move { path.move(to: p) } else { path.addLine(to: p) }
        }
    }
    private func radial(_ a: Double, _ r0: Double, _ r1: Double, _ c: CGContext) {
        let ra = max(r0, lod.rMin - 2 / s), rb = min(r1, lod.rMax + 2 / s)
        if ra >= rb { return }
        if !lod.full {
            let eps = 1e-3 * winLen + 1e-9
            if clip(a - eps, a + eps) == nil { return }
        }
        c.move(to: pt(a, ra)); c.addLine(to: pt(a, rb))
    }
    /// Line width: almost constant on screen, grows as zoom^0.15.
    private func lineW(_ base: Double, _ minPx: Double = 0.7) -> Double {
        let screen = s >= 1 ? base * unit * min(pow(s, 0.15), 2) : base * unit * s
        return max(screen, minPx) / s
    }
    private func setStroke(_ c: CGContext, _ color: UInt32, _ alpha: Double, _ w: Double) {
        c.setStrokeColor(cg(withAlpha(color, alpha)))
        c.setLineWidth(w)
        c.setLineCap(.butt)
    }

    // ── Text ─────────────────────────────────────────────────────────────────

    private func onBottom(_ a: Double) -> Bool { sin(a + lod.rot) >= 0 }

    /// Straight line centred on p, size in content units, dy — shift down.
    private func text(_ t: String, at p: CGPoint, rot: Double, size: Double, dy: Double, _ c: CGContext) {
        let l = face.layout(t)
        let k = size / 100
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: rot)
        c.scaleBy(x: k, y: -k)
        c.textMatrix = .identity
        c.textPosition = CGPoint(x: -l.width / 2, y: -dy / k)
        CTLineDraw(l.line, c)
        c.restoreGState()
    }

    /// Text bent along the arc of radius r, centred on angle a.
    private func arcText(_ t: String, _ a: Double, _ r: Double, size: Double, dy: Double, spacing: Double, bottom: Bool, _ c: CGContext) {
        let l = face.layout(t, spacing: spacing)
        let k = size / 100
        c.textMatrix = .identity
        for gl in l.glyphs {
            let mid = (gl.x + gl.adv / 2 - l.width / 2) * k
            let ang = bottom ? a - mid / r : a + mid / r
            let p = pt(ang, r)
            c.saveGState()
            c.translateBy(x: p.x, y: p.y)
            c.rotate(by: bottom ? ang - .pi / 2 : ang + .pi / 2)
            c.scaleBy(x: k, y: -k)
            var glyph = gl.glyph
            var pos = CGPoint(x: -gl.adv / 2, y: -dy / k)
            CTFontDrawGlyphs(gl.font, &glyph, &pos, 1, c)
            c.restoreGState()
        }
    }

    /// Tangential label. size and fitW in content units.
    private func label(_ t: String, _ a: Double, _ r: Double, _ size: Double, _ color: UInt32, digits: Bool, fitW: Double = 0, _ c: CGContext) {
        if size * s < 2.5 { return }
        let reach = size * 3
        if r < lod.rMin - reach || r > lod.rMax + reach { return }
        var sz = size
        var rot = onBottom(a) ? a - .pi / 2 : a + .pi / 2
        if digits && sideways(a) {
            // The arc runs vertically on screen: digits turn exactly a quarter from it.
            rot = cos(a + lod.rot) >= 0 ? a : a + .pi
            let w = face.width(t, 1)
            let maxW = fitW > 0 ? fitW / size : digitH
            if w > maxW { sz = size * maxW / w }
        }
        c.setFillColor(cg(color))
        text(t, at: pt(a, r), rot: rot, size: sz, dy: digits ? digitH * sz / 2 : face.centre * sz, c)
    }
    private func sideways(_ a: Double) -> Bool { abs(cos(a + lod.rot)) > abs(sin(a + lod.rot)) }

    // ── LOD tiers ────────────────────────────────────────────────────────────

    private func tierValue(_ i: Int) -> Double {
        if tiers == nil { return tierVis(i, s, outerR, totalSec) }
        return tierVis(i, sHi, outerR, totalSec) > 0 ? 1 : 0
    }
    private func tierCtx(_ i: Int) -> CGContext {
        guard let t = tiers, tierVis(i, sLo, outerR, totalSec) < 1 else { return main }
        tierMask |= 1 << i
        return t(i)
    }

    private func gradient(_ colors: [UInt32], _ pos: [Double]) -> CGGradient {
        CGGradient(colorsSpace: sRGB, colors: colors.map(cg) as CFArray, locations: pos.map { CGFloat($0) })!
    }

    // ── Drawing ──────────────────────────────────────────────────────────────

    func draw() {
        drawDisc()
        if ds.rays { drawRays() }
        drawRims()
        drawTimeLabels()
        drawMonthLabels()
        if st.showOrbits { drawOrbits() }
        if !events.all.isEmpty { drawEvents() }
        drawTimeTicks()
    }

    private func monthFrac(_ m: Int) -> Double { m <= 12 ? tm.fracOf(Civil.at(tm.year, m, 1)) : 1 }

    private func drawDisc() {
        let c = main
        let centre = CGPoint(x: lx, y: ly)
        // Volume: soft shadow under the wheel.
        if ds.volume > 0 && lod.rMax > outerR * 0.8 && s < 40 {
            let p = CGPoint(x: lx, y: ly + 12 * unit * ds.volume)
            let col = lk.dark ? BLACK : mix(lk.accent, BLACK, 0.5)
            let a = 0.55 * ds.volume * (lk.dark ? 1 : 0.45)
            let gr = gradient([withAlpha(col, 0), withAlpha(col, 0), withAlpha(col, a), withAlpha(col, 0)], [0, 0.74, 0.82, 1])
            c.drawRadialGradient(gr, startCenter: p, startRadius: 0, endCenter: p, endRadius: outerR * 1.12, options: [])
        }
        let maskEnd = holeR + (outerR - holeR) * 0.92
        let needMask = (ds.ring || ds.grad < 0.999) && lod.rMin < maskEnd
        if needMask { c.saveGState(); c.beginTransparencyLayer(auxiliaryInfo: nil) }

        slice(nowFrac - 0.5, nowFrac, lk.sectorPast)
        slice(nowFrac, nowFrac + 0.5, lk.sectorFuture)

        if lk.monthAlpha > 0 {
            setStroke(c, lk.line, lk.monthAlpha, lineW(1.6, 1))
            for m in 1...12 { radial(tm.angleOf(monthFrac(m)), 0, outerR, c) }
            c.strokePath()
        }
        setStroke(c, lk.astroColor, 0.5, lineW(0.7))
        for (m, d) in [(3, 20), (6, 21), (9, 22), (12, 21)] { radial(tm.angleOf(tm.fracOf(Civil.at(tm.year, m, d))), 0, outerR, c) }
        c.strokePath()
        setStroke(c, lk.line, lk.seasonAlpha, lineW(2.8, 1.2))
        for m in [3, 6, 9, 12] { radial(tm.angleOf(monthFrac(m)), 0, outerR, c) }
        c.strokePath()

        if ds.volume > 0 && lod.rMax > holeR && s < 40 { // highlight from the top left
            let p = CGPoint(x: lx - outerR * 0.45, y: ly - outerR * 0.55)
            c.saveGState()
            c.addEllipse(in: CGRect(x: lx - outerR, y: ly - outerR, width: 2 * outerR, height: 2 * outerR))
            c.clip()
            c.drawRadialGradient(gradient([withAlpha(WHITE, 0.15 * ds.volume), withAlpha(WHITE, 0)], [0, 1]),
                                 startCenter: p, startRadius: 0, endCenter: p, endRadius: outerR * 1.35, options: [])
            c.restoreGState()
        }

        if needMask { // hole + gradient from it to the rim
            let hk = holeR / maskEnd, gr = clamp(ds.grad, 0, 1)
            let al: [Double] = ds.ring ? [0, 0, gr, gr + (1 - gr) * 0.6, 1] : [gr, gr + (1 - gr) * 0.6, 1]
            let pos: [Double] = ds.ring ? [0, hk * 0.995, hk, hk + (1 - hk) * 0.55, 1] : [0, 0.55, 1]
            c.setBlendMode(.destinationIn)
            c.drawRadialGradient(gradient(al.map { withAlpha(BLACK, $0) }, pos), startCenter: centre, startRadius: 0,
                                 endCenter: centre, endRadius: maskEnd, options: [.drawsAfterEndLocation])
            c.endTransparencyLayer()
            c.restoreGState()
        }
    }

    private func slice(_ f0: Double, _ f1: Double, _ color: UInt32) {
        guard abs(f1 - f0) > 1e-12, let (a, b) = clip(tm.angleOf(f0), tm.angleOf(f1)) else { return }
        let rIn = max(0, lod.rMin - 4 / s), rOut = min(outerR, lod.rMax + 4 / s)
        if rIn >= rOut { return }
        let p = CGMutablePath()
        arc(p, rOut, a, b, move: true)
        if rIn <= 1e-9 { p.addLine(to: CGPoint(x: lx, y: ly)) } else { arc(p, rIn, b, a, move: false) }
        p.closeSubpath()
        main.setFillColor(cg(color))
        main.addPath(p)
        main.fillPath()
    }

    private func drawRays() {
        setStroke(main, lk.accent, lk.dark ? 0.30 : 0.42, lineW(0.55, 0.8))
        let r0 = ds.ring ? holeR : outerR * 0.06
        for d in 0...tm.totalDays {
            let f = Double(d) * 86400 / totalSec
            if visible(f - 0.002, f + 0.002) { radial(tm.angleOf(f), r0, outerR, main) }
        }
        main.strokePath()
    }

    private func ring(_ r: Double, _ color: UInt32, _ w: Double, glow: Double) {
        if r < lod.rMin - 4 / s || r > lod.rMax + 4 / s { return }
        guard let (a, b) = clip(0, 2 * .pi) else { return }
        let p = CGMutablePath()
        arc(p, r, a, b, move: true)
        main.saveGState()
        if glow > 0 { main.setShadow(offset: .zero, blur: glow * BLUR_K, color: cg(withAlpha(lk.accent, 0.9))) }
        main.setStrokeColor(cg(color))
        main.setLineWidth(w)
        main.setLineCap(.butt)
        main.addPath(p)
        main.strokePath()
        main.restoreGState()
    }

    private func drawRims() {
        ring(outerR, lk.ringColor, lineW(lk.ringWidth), glow: glowPx * 0.8)
        if ds.ring && ds.holeLine {
            ring(holeR, ds.outline > 0 ? lk.ringColor : withAlpha(lk.accent, 0.7), lineW(ds.outline > 0 ? 2.4 : 1.4), glow: 0)
        }
    }

    private func drawTimeLabels() {
        let rows = timeLabelRows(outerR, totalSec, digitH)
        let wf = face.width("00", 1)
        let gapD = 0.25 * digitH * timeLabelFont(0, outerR, totalSec)
        let dayIn = eventBaseR(outerR, totalSec, digitH) + gapD, dayOut = outerR - gapD
        let dayMid = (dayIn + dayOut) / 2
        let dayArc = 2 * .pi * dayMid * TIME_STEPS[0] / totalSec
        let bigSize = min(0.45 * dayArc / digitH, (dayOut - dayIn) / wf)
        for i in 0..<4 {
            let step = TIME_STEPS[i], rc = rows[i]
            let f = min(timeLabelFont(i, outerR, totalSec), 0.8 * 2 * .pi * rc * step / totalSec / wf)
            let vis = tierValue(Tier.label0 + i)
            if vis <= 0 { continue }
            let c = tierCtx(Tier.label0 + i)
            if rc + f < lod.rMin || rc - f > lod.rMax { continue }
            let k0 = Int((fLo * totalSec / step).rounded(.down)), k1 = Int((fHi * totalSec / step).rounded(.up))
            if k1 - k0 > 3000 { continue }
            let perYear = Int((totalSec / step).rounded())
            for k in k0...k1 {
                if !visible(Double(k) * step / totalSec, Double(k + 1) * step / totalSec) { continue }
                let kc = canonK(k, perYear)
                let t: String
                if i == 0 { t = String(Civil.ymd(Civil.dayIndex(tm.yearStart) + kc).d) } else {
                    let v = floorMod(k, i == 1 ? 24 : 60)
                    t = v < 10 ? "0\(v)" : "\(v)"
                }
                let fmid = (Double(kc) + 0.5) * step / totalSec
                let col = mulAlpha(fmid <= nowFrac ? lk.dayNumPast : lk.dayNumFuture, vis)
                let am = tm.angleOf(fmid)
                if sideways(am) && bigSize > f {
                    if i == 0 {
                        label(t, am, dayMid, bigSize, col, digits: true, fitW: dayOut - dayIn, c)
                        continue
                    }
                    let noon = ((fmid * totalSec / 86400).rounded(.down) + 0.5) * 86400 / totalSec
                    let half = 0.5 * (digitH * bigSize + f) / (2 * .pi * rc)
                    if abs(fmid - noon) < half * 1.3 { continue }
                }
                label(t, am, rc, f, col, digits: true, c)
            }
        }
    }

    private func drawMonthLabels() {
        let base = (outerR + g.innerR) / 2
        let r = ds.ring ? max(base, holeR + 26 * unit) : base
        let size = (lk.font.caps ? 11.0 : 13.5) * unit
        if size * s < 2.5 || r < lod.rMin - size * 3 || r > lod.rMax + size * 3 { return }
        for m in 1...12 {
            let f0 = monthFrac(m), f1 = monthFrac(m + 1)
            if !visible(f0, f1) { continue }
            let a = tm.angleOf((f0 + f1) / 2)
            // The month nearest to now decides: in December "January" is the next one.
            let mid = (f0 + f1) / 2
            let end = f1 - (mid - nowFrac + 0.5).rounded(.down)
            main.setFillColor(cg(end <= nowFrac ? lk.labelPast : lk.labelFuture))
            arcText(lk.font.caps ? monthNames[m - 1].uppercased() : monthNames[m - 1], a, r, size: size,
                    dy: face.centre * size, spacing: lk.font.spacing, bottom: onBottom(a), main)
        }
    }

    private func drawOrbits() {
        let au = g.tipR
        main.setStrokeColor(cg(lk.dark ? withAlpha(WHITE, 0.06) : withAlpha(BLACK, 0.10)))
        main.setLineWidth(0.8 / s)
        for p in Astro.others + (tm.kepler ? [Astro.earth] : []) {
            let o = p.elements(tm.jdNow)
            if o.a * (1 + o.e) * au * 1.001 < lod.rMin || o.a * (1 - o.e) * au * 0.999 > lod.rMax { continue }
            var nu0 = 0.0, nu1 = 2 * Double.pi
            if !lod.full {
                let l1 = tm.lamOfAngle(lod.aLo), l2 = tm.lamOfAngle(lod.aHi)
                nu0 = min(l1, l2) - o.peri - 0.12
                nu1 = max(l1, l2) - o.peri + 0.12
            }
            let rs = o.a * au * s
            let step = rs > 2 ? sqrt(2.4 / rs) : 0.6
            let n = Int(clamp(((nu1 - nu0) / step).rounded(.up), 8, 4096))
            let path = CGMutablePath()
            for i in 0...n {
                let q = p.pointAt(o, nu0 + (nu1 - nu0) * Double(i) / Double(n))
                let v = pt(tm.spaceAngle(atan2(q.y, q.x)), hypot(q.x, q.y) * au)
                if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
            }
            main.addPath(path)
            main.strokePath()
        }
    }

    private func drawTimeTicks() {
        let r0 = ds.ring ? holeR : 0
        let ta = lk.tickAlpha
        func ticks(_ step: Int, skip: Int, _ tier: Int, _ alpha: Double, _ w: Double) {
            let vis = tierValue(tier)
            if vis <= 0 { return }
            let c = tierCtx(tier)
            let st = Double(step)
            let k0 = Int((fLo * totalSec / st).rounded(.up)), k1 = Int((fHi * totalSec / st).rounded(.down))
            if k1 - k0 > 6000 || k1 < k0 { return }
            setStroke(c, lk.line, alpha * vis, w)
            for k in k0...k1 where skip == 0 || floorMod(k * step, skip) != 0 { radial(tm.angleOf(Double(k) * st / totalSec), r0, outerR, c) }
            c.strokePath()
        }
        if !ds.rays {
            let vis = tierValue(Tier.week)
            if vis > 0 {
                let c = tierCtx(Tier.week)
                setStroke(c, lk.line, ta * 2.6 * vis, lineW(0.55, 1))
                let d0 = Civil.dayIndex(tm.yearStart)
                let k0 = Int((fLo * totalSec / 86400).rounded(.up)), k1 = Int((fHi * totalSec / 86400).rounded(.down))
                if k0 <= k1 {
                    for k in k0...k1 where Civil.weekday(d0 + canonK(k, tm.totalDays)) == 0 {
                        radial(tm.angleOf(Double(k) * 86400 / totalSec), r0, outerR, c)
                    }
                }
                c.strokePath()
            }
            ticks(86400, skip: 0, Tier.day, ta * 2, lineW(0.42, 1))
        }
        ticks(3600, skip: 86400, Tier.hour, ta, lineW(0.175))
        ticks(60, skip: 3600, Tier.min, ta * 0.85, lineW(0.12))
        ticks(1, skip: 60, Tier.sec, ta * 0.75, lineW(0.08))
    }

    // ── Events ───────────────────────────────────────────────────────────────

    private func drawEvents() {
        let bandW = (ds.rays ? 5.0 : 7.0) * unit, bandGap = 1.5 * unit, laneGap = 0.6 * unit
        let baseR = eventBaseR(outerR, totalSec, digitH)
        let minBandR = max(g.innerR, holeR) + bandW / 2 + bandGap
        let space = baseR - bandW / 2 - minBandR
        let maxLayers = space > 0 ? Int(space / (bandW + bandGap)) + 1 : 1
        let pxPerFrac = 2 * .pi * baseR * s
        var overflow: [Int: (n: Int, f: Double)] = [:]
        var tiny: [UInt32: CGMutablePath] = [:]

        events.forVisible(full: lod.full, fLo, fHi) { b in
            if !visible(b.startFrac, b.endFrac) { return }
            if b.layer >= maxLayers {
                let key = Int((b.startFrac * 50).rounded(.down))
                overflow[key] = ((overflow[key]?.n ?? 0) + 1, overflow[key]?.f ?? b.startFrac)
                return
            }
            let sweep = b.endFrac - b.startFrac
            if sweep * pxPerFrac < 0.5 { return }
            let rRow = clamp(baseR - Double(b.layer) * (bandW + bandGap) - bandW / 2, minBandR, max(baseR, minBandR))
            let laneW = (bandW - Double(b.lanes - 1) * laneGap) / Double(b.lanes)
            if laneW <= 0 { return }
            let r = rRow + bandW / 2 - laneW / 2 - Double(b.lane) * (laneW + laneGap)
            if r + laneW / 2 < lod.rMin || r - laneW / 2 > lod.rMax { return }
            let a0 = tm.angleOf(b.startFrac), a1 = tm.angleOf(b.endFrac)
            let isPast = b.endFrac <= nowFrac
            let alpha = isPast ? lk.eventPastAlpha : 1
            let col = lk.eventColor(b.event.color, b.event.calendarId)

            if abs(a1 - a0) * r * s < 3 || laneW * s < 3 { // tiny on screen: one shared path per colour
                let key = withAlpha(col, alpha)
                let path = tiny[key] ?? CGMutablePath()
                tiny[key] = path
                let am = (a0 + a1) / 2, ha = max(abs(a1 - a0), 0.8 / (r * s)) / 2, hw = max(laneW / 2, 0.4 / s)
                path.move(to: pt(am - ha, r - hw)); path.addLine(to: pt(am - ha, r + hw))
                path.addLine(to: pt(am + ha, r + hw)); path.addLine(to: pt(am + ha, r - hw))
                path.closeSubpath()
                return
            }
            let halfW = laneW / 2
            guard let path = bandPath(r, halfW, a0, a1, ds.roundEvents ? 1 : 0.7) else { return }
            var ow = 0.0
            if ds.outline > 0 { ow = min(max(laneW * 0.16 * ds.outline, 1.1 / s), max(2.2 * ds.outline * lod.density / 2.75 / s, 1.1 / s)) }
            let fill = ds.outline > 0 ? mix(lk.bd.bg1, col, 0.10) : col
            let c = main
            c.saveGState()
            if glowPx > 0 && !isPast { c.setShadow(offset: .zero, blur: glowPx * 0.7 * BLUR_K, color: cg(withAlpha(col, 0.85))) }
            c.setFillColor(cg(withAlpha(fill, alpha)))
            c.addPath(path)
            c.fillPath()
            c.restoreGState()
            if ow > 0 {
                c.setStrokeColor(cg(withAlpha(col, alpha)))
                c.setLineWidth(ow * 1.6); c.setLineCap(.butt); c.setLineJoin(.round)
                c.addPath(path)
                c.strokePath()
            } else if ds.volume > 0 && abs(a1 - a0) * r > laneW * 2 { // cartoon highlight
                let capA = halfW / r * (a1 >= a0 ? 1 : -1)
                if let (p, q) = clip(a0 + capA, a1 - capA) {
                    let h = CGMutablePath()
                    arc(h, r + halfW * 0.5, p, q, move: true)
                    c.setStrokeColor(cg(withAlpha(WHITE, 0.30 * ds.volume * alpha)))
                    c.setLineWidth(laneW * 0.13); c.setLineCap(.round)
                    c.addPath(h)
                    c.strokePath()
                }
            }
            title(b, r, laneW, a0, a1, fill, alpha, dayPlus: sweep >= LARGE_BAND_FRAC)
        }
        for (col, path) in tiny { main.setFillColor(cg(col)); main.addPath(path); main.fillPath() }

        let oR = clamp(minBandR + bandGap * 0.5, g.innerR + bandW * 0.5, max(baseR, g.innerR + bandW * 0.5))
        for (_, v) in overflow {
            let a0 = tm.angleOf(v.f), a1 = tm.angleOf(v.f + 0.015)
            let p = CGMutablePath()
            arc(p, oR, a0, a1, move: true)
            main.setStrokeColor(cg(withAlpha(lk.accent, 0.55)))
            main.setLineWidth(bandW * 0.6); main.setLineCap(.round)
            main.addPath(p)
            main.strokePath()
            label("+\(v.n)", (a0 + a1) / 2, oR, clamp(bandW * 0.9 * s, 6, 40) / s, withAlpha(lk.ink, 0.85), digits: false, main)
        }
    }

    /// "Bent squircle": ring sector with rounded corners, cut straight by the window.
    private func bandPath(_ r: Double, _ halfW: Double, _ a0: Double, _ a1: Double, _ roundK: Double) -> CGPath? {
        guard let (c0, c1) = clip(a0, a1) else { return nil }
        let ro = r + halfW, ri = r - halfW
        let sgn = a1 >= a0 ? 1.0 : -1.0
        let cr = min(halfW * roundK, abs(a1 - a0) * r / 2)
        let ca = cr / r * sgn
        var startCut = c0 != a0, endCut = c1 != a1
        if startCut && sgn * (c0 - (a0 + ca)) < 0 { startCut = false }
        if endCut && sgn * ((a1 - ca) - c1) < 0 { endCut = false }
        var cs = startCut ? c0 : a0, ce = endCut ? c1 : a1
        if startCut && sgn * ((a1 - ca) - cs) < 0 { cs = a1 - ca }
        if endCut && sgn * (ce - (a0 + ca)) < 0 { ce = a0 + ca }

        let p = CGMutablePath()
        func corner(_ from: CGPoint, _ q: CGPoint, _ to: CGPoint) {
            let k = 0.5523
            p.addCurve(to: to, control1: CGPoint(x: from.x + (q.x - from.x) * k, y: from.y + (q.y - from.y) * k),
                       control2: CGPoint(x: to.x + (q.x - to.x) * k, y: to.y + (q.y - to.y) * k))
        }
        arc(p, ro, startCut ? cs : a0 + ca, endCut ? ce : a1 - ca, move: true)
        if endCut { p.addLine(to: pt(ce, ri)) } else {
            corner(pt(a1 - ca, ro), pt(a1, ro), pt(a1, ro - cr))
            p.addLine(to: pt(a1, ri + cr))
            corner(pt(a1, ri + cr), pt(a1, ri), pt(a1 - ca, ri))
        }
        arc(p, ri, endCut ? ce : a1 - ca, startCut ? cs : a0 + ca, move: false)
        if !startCut {
            corner(pt(a0 + ca, ri), pt(a0, ri), pt(a0, ri + cr))
            p.addLine(to: pt(a0, ro - cr))
            corner(pt(a0, ro - cr), pt(a0, ro), pt(a0 + ca, ro))
        }
        p.closeSubpath()
        return p
    }

    // ── Event titles: ≥ 1 day along the arc, shorter — along the radius ──────

    private func title(_ b: EventBand, _ r: Double, _ bandW: Double, _ a0: Double, _ a1: Double, _ bg: UInt32, _ alpha: Double, dayPlus: Bool) {
        if b.event.title.allSatisfy(\.isWhitespace) { return }
        let arcLen = abs(a1 - a0) * r
        let maxFs = dayPlus ? bandW * 0.52 : min(bandW * 0.30, arcLen / 1.25)
        if maxFs * s < 5 { return }
        var tl = b.title
        if tl == nil || tl!.bandW != bandW || abs(tl!.arcLen - arcLen) > 1e-9 * arcLen || tl!.face !== face || tl!.dayPlus != dayPlus {
            tl = layoutTitle(b.event.title, arcLen, bandW, maxFs, dayPlus)
            b.title = tl
        }
        guard let t = tl, !t.lines.isEmpty, t.fs * s >= 5, t.fs * s <= 1500 else { return }
        main.setFillColor(cg(luminance(bg) * alpha > 150 ? 0xD9140A1E : 0xF0FFFFFF))
        let am = (a0 + a1) / 2, n = Double(t.lines.count)
        if dayPlus {
            let bottom = onBottom(am)
            for (i, line) in t.lines.enumerated() {
                let v = (Double(i) - (n - 1) / 2) * t.fs * 1.15 + face.centre * t.fs
                arcText(line, am, r, size: t.fs, dy: v, spacing: 0, bottom: bottom, main)
            }
        } else {
            let sign = st.counterClockwise ? 1.0 : -1.0
            var rot = atan2(sin(am) * sign, cos(am) * sign)
            if cos(rot + lod.rot) < 0 { rot += .pi }
            for (i, line) in t.lines.enumerated() {
                let v = (Double(i) - (n - 1) / 2) * t.fs * 1.25 + face.centre * t.fs
                text(line, at: pt(am, r), rot: rot, size: t.fs, dy: v, main)
            }
        }
    }

    private func layoutTitle(_ raw: String, _ arcLen: Double, _ bandW: Double, _ maxFs: Double, _ dayPlus: Bool) -> TitleLayout {
        let words = (raw.count > 200 ? String(raw.prefix(200)) + "…" : raw).split(whereSeparator: \.isWhitespace).map(String.init)
        let avail = dayPlus ? arcLen * 0.90 : bandW * 0.9
        var fs = maxFs
        while fs >= bandW * (dayPlus ? 0.02 : 0.01) {
            let fit = dayPlus ? bandW * 0.92 / (fs * 1.15) : arcLen / (fs * 1.25)
            if let l = wrap(words, fs, avail, Int(clamp(fit, 1, 8))) {
                return TitleLayout(bandW: bandW, arcLen: arcLen, face: face, dayPlus: dayPlus, fs: fs, lines: l)
            }
            fs *= 0.84
        }
        return TitleLayout(bandW: bandW, arcLen: arcLen, face: face, dayPlus: dayPlus, fs: fs, lines: [])
    }

    private func wrap(_ words: [String], _ fs: Double, _ maxW: Double, _ maxLines: Int) -> [String]? {
        var lines: [String] = []
        var cur = ""
        for w in words {
            let cand = cur.isEmpty ? w : cur + " " + w
            if face.width(cand, fs) <= maxW { cur = cand; continue }
            if cur.isEmpty || face.width(w, fs) > maxW { return nil }
            lines.append(cur)
            if lines.count >= maxLines { return nil }
            cur = w
        }
        if !cur.isEmpty { lines.append(cur) }
        return lines
    }
}
