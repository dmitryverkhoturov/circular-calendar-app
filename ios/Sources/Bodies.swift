import QuartzCore
import UIKit

// Dynamic layer (port of drawBodies): the "now" hand, Sun, planets, Earth, Moon.
// Small bodies are cached images moved as layers; a body larger than the cache limit
// is drawn straight into a viewport-sized layer.

private struct Body {
    enum Kind: Hashable { case sun, plain(day: UInt32, night: UInt32), saturn, earth }
    let kind: Kind
    let x, y, r: Double   // screen px
    let light: Double     // screen angle towards the Sun
    var extent: Double {
        switch kind {
        case .sun: return 5
        case .saturn: return 2.3
        case .earth: return 1.1
        case .plain: return 1
        }
    }
}

private func lighten(_ c: UInt32) -> UInt32 { mix(c, WHITE, 0.5) }

private func paint(_ b: Body, _ c: CGContext, x: Double, y: Double, light: Double) {
    let p = CGPoint(x: x, y: y), r = b.r
    func grad(_ cs: [UInt32], _ pos: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: sRGB, colors: cs.map(cg) as CFArray, locations: pos)! }
    func disc(_ day: UInt32, _ night: UInt32) {
        let alpha = 0.45 + 0.55 * fade(r, 1.5, 6)
        c.saveGState()
        c.setAlpha(alpha)
        c.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        if r < 1.6 { c.setFillColor(cg(day)); c.fillPath() } else {
            c.clip()
            let ux = cos(light) * r, uy = sin(light) * r
            c.drawLinearGradient(grad([night, night, day, lighten(day)], [0, 0.44, 0.56, 1]),
                                 start: CGPoint(x: x - ux, y: y - uy), end: CGPoint(x: x + ux, y: y + uy), options: [])
        }
        c.restoreGState()
    }
    switch b.kind {
    case .sun:
        c.drawRadialGradient(grad([0xFFFFE9A8, 0x55FFC24D, 0x1AFFA53A, 0x00FF9A30], [0.18, 0.22, 0.44, 1]),
                             startCenter: p, startRadius: 0, endCenter: p, endRadius: r * 5, options: [])
        c.drawRadialGradient(grad([0xFFFFFCF0, 0xFFFFE7A0, 0xFFF7B548], [0, 0.7, 1]),
                             startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
    case let .plain(day, night): disc(day, night)
    case .saturn:
        if r >= 1.2 {
            c.setStrokeColor(cg(withAlpha(0xFFE6D3A0, 0.33 * fade(r, 1, 5))))
            c.setLineWidth(r * 0.95)
            c.strokeEllipse(in: CGRect(x: x - r * 1.75, y: y - r * 1.75, width: r * 3.5, height: r * 3.5))
        }
        disc(Astro.saturn.color, Astro.saturn.nightColor)
    case .earth:
        disc(Astro.earth.color, Astro.earth.nightColor)
        if r > 5 {
            c.setStrokeColor(cg(0x5580C8FF))
            c.setLineWidth(r * 0.05)
            c.strokeEllipse(in: CGRect(x: x - r * 1.035, y: y - r * 1.035, width: r * 2.07, height: r * 2.07))
        }
    }
}

final class BodiesLayer {
    let root = CALayer()
    private let big = CALayer()
    private let arrow = CALayer()
    private let diamond = CAShapeLayer()
    private let moonOrbit = CAShapeLayer()
    private var discs: [CALayer] = []
    private struct ImageKey: Hashable { let kind: Body.Kind; let step: Int }
    private var images: [ImageKey: CGImage] = [:]
    private var bigShown: [Double] = []
    private static let maxImagePx = 1024.0

    init() {
        root.anchorPoint = .zero
        big.anchorPoint = .zero
        arrow.anchorPoint = CGPoint(x: 0, y: 0.5)
        moonOrbit.fillColor = nil
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 1, y: 0)); p.addLine(to: CGPoint(x: 0, y: 0.55))
        p.addLine(to: CGPoint(x: -0.55, y: 0)); p.addLine(to: CGPoint(x: 0, y: -0.55)); p.closeSubpath()
        diamond.path = p
        [big, arrow, diamond, moonOrbit].forEach(root.addSublayer)
    }

    func update(_ cam: CameraState, w: Double, h: Double, tm: TimeMap, settings: WheelSettings, look: Look, density: Double) {
        let g = WheelGeom(w, h), s = cam.s, au = g.tipR * s
        let na = tm.nowAngle + cam.th
        let earthDist = au * tm.earthDistAu
        let ex = cam.ox + cos(na) * earthDist, ey = cam.oy + sin(na) * earthDist
        let earthPx = au * Astro.earth.radiusKm / AU_KM
        func lineW(_ base: Double, _ minPx: Double) -> Double {
            max(s >= 1 ? base * g.unit * min(pow(s, 0.15), 2) : base * g.unit * s, minPx)
        }

        // Hand from the Sun to the Earth, only the visible part.
        let lod = computeLod(0, 0, w, h, origin: (0, 0), th: cam.th, s: 1, ox: cam.ox, oy: cam.oy, density: density)
        let ra = max(0, lod.rMin - 20), rb = min(earthDist, lod.rMax + 20)
        arrow.isHidden = ra >= rb
        if ra < rb {
            let lw = lineW(3, 1.5)
            arrow.bounds = CGRect(x: 0, y: 0, width: rb - ra, height: lw)
            arrow.position = CGPoint(x: cam.ox + cos(na) * ra, y: cam.oy + sin(na) * ra)
            arrow.setAffineTransform(CGAffineTransform(rotationAngle: na))
            arrow.cornerRadius = lw / 2
            arrow.backgroundColor = cg(look.arrowColor)
            let glow = look.d.glow * 16 * density / 2.75
            arrow.shadowOpacity = glow > 0 ? 0.9 : 0
            arrow.shadowColor = cg(look.arrowColor)
            arrow.shadowOffset = .zero
            arrow.shadowRadius = glow * 0.577
            arrow.shadowPath = CGPath(rect: arrow.bounds, transform: nil)
        }
        let da = 1 - fade(earthPx, 3, 9)
        diamond.isHidden = da <= 0
        diamond.opacity = Float(da)
        diamond.fillColor = cg(look.arrowColor)
        let ds = lineW(3.8, 3)
        diamond.position = CGPoint(x: ex, y: ey)
        diamond.setAffineTransform(CGAffineTransform(rotationAngle: na).scaledBy(x: ds, y: ds))

        // Bodies.
        var bodies: [Body] = []
        func add(_ k: Body.Kind, _ x: Double, _ y: Double, _ r: Double) {
            let b = Body(kind: k, x: x, y: y, r: max(r, 1.5), light: atan2(cam.oy - y, cam.ox - x))
            let e = b.r * b.extent + 4
            if x + e >= 0 && x - e <= w && y + e >= 0 && y - e <= h { bodies.append(b) }
        }
        add(.sun, cam.ox, cam.oy, max(au * Astro.sunRadiusKm / AU_KM, 1.3))
        for p in Astro.others {
            let o = p.at(tm.jdNow), a = tm.spaceAngle(o.lambda) + cam.th
            add(p === Astro.saturn ? .saturn : .plain(day: p.color, night: p.nightColor),
                cam.ox + cos(a) * o.r * au, cam.oy + sin(a) * o.r * au, au * p.radiusKm / AU_KM)
        }
        let moon = Astro.moon(tm.jdNow), md = au * moon.km / AU_KM, ma = tm.spaceAngle(moon.lambda) + cam.th
        if da < 0.5 { add(.earth, ex, ey, earthPx) }
        if md >= 14 { add(.plain(day: 0xFFCFCFCF, night: 0xFF2A2A2E), ex + cos(ma) * md, ey + sin(ma) * md, au * Astro.moonRadiusKm / AU_KM) }
        moonOrbit.isHidden = !(settings.showOrbits && md >= 14 && md <= 2000)
        if !moonOrbit.isHidden {
            moonOrbit.path = CGPath(ellipseIn: CGRect(x: ex - md, y: ey - md, width: 2 * md, height: 2 * md), transform: nil)
            moonOrbit.strokeColor = cg(withAlpha(look.dark ? WHITE : BLACK, 0.08))
            moonOrbit.lineWidth = 0.8
        }

        let huge = bodies.filter { $0.r * $0.extent * 2 > Self.maxImagePx }
        let small = bodies.filter { $0.r * $0.extent * 2 <= Self.maxImagePx }
        while discs.count < small.count {
            let l = CALayer()
            root.addSublayer(l)
            discs.append(l)
        }
        for (i, l) in discs.enumerated() {
            l.isHidden = i >= small.count
            if l.isHidden { continue }
            let b = small[i], size = b.r * b.extent * 2
            // Cached at √2 steps, always shown slightly reduced.
            let step = Int((2 * log2(b.r) - 1e-9).rounded(.up))
            let kr = pow(2, Double(step) / 2)
            let px = Int((kr * b.extent * 2).rounded(.up)) + 4
            let key = ImageKey(kind: b.kind, step: step)
            if images[key] == nil {
                if images.count > 120 { images.removeAll() }
                let c = makeContext(px, px)
                paint(Body(kind: b.kind, x: 0, y: 0, r: kr, light: 0), c, x: Double(px) / 2, y: Double(px) / 2, light: 0)
                images[key] = c.makeImage()
            }
            l.contents = images[key]
            let shown = size * Double(px) / (kr * b.extent * 2)
            l.bounds = CGRect(x: 0, y: 0, width: shown, height: shown)
            l.position = CGPoint(x: b.x, y: b.y)
            l.setAffineTransform(CGAffineTransform(rotationAngle: b.light))
        }

        big.isHidden = huge.isEmpty
        if huge.isEmpty { bigShown = [] } else {
            // Redraw only when something moved by a visible amount.
            let sig = huge.flatMap { [$0.x, $0.y, $0.r, $0.light * $0.r] } + [w, h]
            if sig.count != bigShown.count || zip(sig, bigShown).contains(where: { abs($0 - $1) > 0.25 }) {
                bigShown = sig
                let k = 0.5
                let c = makeContext(Int(w * k), Int(h * k))
                c.scaleBy(x: k, y: k)
                huge.forEach { paint($0, c, x: $0.x, y: $0.y, light: $0.light) }
                big.contents = c.makeImage()
                big.bounds = CGRect(x: 0, y: 0, width: w, height: h)
            }
        }
    }
}
