import QuartzCore
import UIKit

// Tiles as in maps (see Tiles.kt). Level L is the wheel rasterised at zoom √2^L without camera
// rotation. CoreGraphics draws a tile once on a background thread; on screen it is a CALayer,
// so pan, zoom and rotation only change layer transforms.

let TILE = 512
let TILE_D = 512.0
/// Window margin, px: glow and neighbours' edges reach into the tile.
let TILE_MARGIN = 48.0

func levelScale(_ l: Int) -> Double { pow(2, Double(l) / 2) }
func levelFor(_ s: Double) -> Int { Int((2 * log2(s) - 1e-9).rounded(.up)) }

struct TileKey: Hashable { let l, i, j: Int }

/// Immutable snapshot for the background threads.
final class TileScene {
    let gen: Int
    let w, h, flip, density: Double
    let settings: WheelSettings
    let look: Look
    let tm: TimeMap
    let events: EventIndex
    /// Coarsest always-present level: the whole wheel in 2×2 tiles.
    let baseLevel: Int

    init(gen: Int, w: Double, h: Double, settings: WheelSettings, look: Look, tm: TimeMap, events: EventIndex, flip: Double, density: Double) {
        self.gen = gen; self.w = w; self.h = h; self.settings = settings; self.look = look
        self.tm = tm; self.events = events; self.flip = flip; self.density = density
        baseLevel = Int((2 * log2(TILE_D / (WheelGeom(w, h).keepR * 1.15))).rounded(.down))
    }

    func isEmpty(_ k: TileKey) -> Bool {
        if settings.showOrbits { return false }
        let x0 = Double(k.i) * TILE_D, y0 = Double(k.j) * TILE_D
        return hypot(clamp(0, x0, x0 + TILE_D), clamp(0, y0, y0 + TILE_D)) > WheelGeom(w, h).keepR * 1.15 * levelScale(k.l)
    }

    func lod(_ k: TileKey) -> Lod {
        let sL = levelScale(k.l), g = WheelGeom(w, h)
        let cx = -Double(k.i) * TILE_D, cy = -Double(k.j) * TILE_D
        let m = TILE_MARGIN
        var lod = computeLod(-m, -m, TILE_D + m, TILE_D + m, origin: (g.cx - cx / sL, g.cy - cy / sL), th: 0, s: sL,
                             ox: cx, oy: cy, density: density)
        lod.rot = flip
        return lod
    }
}

func makeContext(_ w: Int, _ h: Int) -> CGContext {
    let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB, bitmapInfo: info)!
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: 1, y: -1)
    c.setShouldSmoothFonts(false)
    return c
}

struct TileImage {
    let key: TileKey
    let gen: Int
    let tm: TimeMap
    var main: CGImage?
    var tiers: [Int: CGImage] = [:]
    var ms = 0.0
}

func renderTile(_ sc: TileScene, _ k: TileKey) -> TileImage {
    var out = TileImage(key: k, gen: sc.gen, tm: sc.tm)
    if sc.isEmpty(k) { return out }
    let t0 = CACurrentMediaTime()
    let sL = levelScale(k.l)
    func begin() -> CGContext {
        let c = makeContext(TILE, TILE)
        c.scaleBy(x: sL, y: sL)
        return c
    }
    let main = begin()
    var tcs: [Int: CGContext] = [:]
    WheelPainter(main, w: sc.w, h: sc.h, tm: sc.tm, settings: sc.settings, look: sc.look, events: sc.events, lod: sc.lod(k),
                 tiers: { n in
                     if let c = tcs[n] { return c }
                     let c = begin()
                     tcs[n] = c
                     return c
                 }, sLo: sL / 2.0.squareRoot() / 1.1, sHi: sL * 1.1).draw()
    out.main = main.makeImage()
    for (n, c) in tcs { out.tiers[n] = c.makeImage() }
    out.ms = (CACurrentMediaTime() - t0) * 1000
    return out
}

struct CameraState: Equatable {
    var s = 1.0, th = 0.0, ox = 0.0, oy = 0.0
}
struct CameraVelocity { var x = 0.0, y = 0.0, th = 0.0, ls = 0.0 }

final class TileEngine {
    private final class Tile {
        let img: TileImage
        var used = 0
        init(_ i: TileImage) { img = i }
        var cost: Int { img.main == nil ? 0 : 1 + img.tiers.count }
    }
    private struct Slot: Hashable { let src, dst: TileKey }
    private final class Sprite {
        let layer = CALayer()
        var tiers: [Int: CALayer] = [:]
        weak var tile: Tile?
        var used = 0
    }

    private static let workers = clamp(ProcessInfo.processInfo.activeProcessorCount - 2, 2, 6)
    private static let newPerFrame = 6
    private static let maxImages = 180

    let root = CALayer()
    private let onReady: () -> Void
    private let queue = OperationQueue()
    private var cache: [TileKey: Tile] = [:]
    private var arrived: [TileImage] = []
    private var inflight = Set<TileKey>()
    private var sprites: [Slot: Sprite] = [:]
    private var frameNo = 0
    private var level = Int.min
    private(set) var scene: TileScene?
    private(set) var lastJobMs = 0.0
    private(set) var fallbacks = 0
    private(set) var holes = 0
    var cachedCount: Int { cache.count }
    var pendingCount: Int { inflight.count + arrived.count }
    var settled: Bool { inflight.isEmpty && arrived.isEmpty && fallbacks == 0 && holes == 0 }

    init(onReady: @escaping () -> Void) {
        self.onReady = onReady
        queue.maxConcurrentOperationCount = Self.workers
        queue.qualityOfService = .userInitiated
        root.anchorPoint = .zero
    }

    /// Old tiles stay visible until fresh ones replace them.
    func setScene(_ sc: TileScene, dropAll: Bool) {
        scene = sc
        if dropAll { cache.removeAll(); arrived.removeAll(); level = .min }
    }

    func trim() {
        guard let sc = scene else { return }
        cache = cache.filter { $0.key.l == sc.baseLevel || $0.value.used == frameNo }
    }

    private struct View { let s, th, ox, oy, w, h: Double }

    private func range(_ l: Int, _ v: View, pad: Double) -> (ClosedRange<Int>, ClosedRange<Int>) {
        let f = levelScale(l) / v.s, c = cos(-v.th), sn = sin(-v.th)
        var x0 = Double.infinity, x1 = -Double.infinity, y0 = Double.infinity, y1 = -Double.infinity
        for (x, y) in [(-pad, -pad), (v.w + pad, -pad), (v.w + pad, v.h + pad), (-pad, v.h + pad)] {
            let dx = x - v.ox, dy = y - v.oy
            let qx = (c * dx - sn * dy) * f / TILE_D, qy = (sn * dx + c * dy) * f / TILE_D
            x0 = min(x0, qx); x1 = max(x1, qx); y0 = min(y0, qy); y1 = max(y1, qy)
        }
        func i(_ x: Double) -> Int { Int(x.rounded(.down)) }
        return (i(x0)...i(x1), i(y0)...i(y1))
    }

    private func onScreen(_ k: TileKey, _ v: View, pad: Double) -> Bool {
        let q = v.s / levelScale(k.l), a = q * cos(v.th), b = q * sin(v.th)
        var x0 = Double.infinity, x1 = -Double.infinity, y0 = Double.infinity, y1 = -Double.infinity
        for (di, dj) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
            let qx = Double(k.i + di) * TILE_D, qy = Double(k.j + dj) * TILE_D
            let x = v.ox + a * qx - b * qy, y = v.oy + b * qx + a * qy
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        }
        return x1 >= -pad && x0 <= v.w + pad && y1 >= -pad && y0 <= v.h + pad
    }

    private func each(_ l: Int, _ v: View, pad: Double, limit: Int, _ f: (TileKey) -> Void) {
        let (xs, ys) = range(l, v, pad: pad)
        if xs.count > limit || ys.count > limit || xs.count * ys.count > limit { return }
        for j in ys { for i in xs {
            let k = TileKey(l: l, i: i, j: j)
            if onScreen(k, v, pad: pad) { f(k) }
        } }
    }

    /// Lays the wheel out for this camera. Returns true if one more frame is needed right away.
    func frame(_ cam: CameraState, _ vel: CameraVelocity, w: Double, h: Double, outerR: Double,
               rotOf: (TimeMap) -> Double) -> Bool {
        guard let sc = scene else { return false }
        frameNo += 1
        install(sc)
        let s = cam.s
        let v = View(s: s, th: cam.th + rotOf(sc.tm), ox: cam.ox, oy: cam.oy, w: w, h: h)
        if level == .min { level = levelFor(s) } else {
            let sL = levelScale(level)
            if s > sL * 1.06 || s < sL / 2.0.squareRoot() / 1.06 { level = levelFor(s) }
        }
        let L = level
        let alphas = (0..<Tier.count).map { tierVis($0, s, outerR, sc.tm.totalSec) }
        fallbacks = 0; holes = 0
        var wants: [(d: Double, k: TileKey)] = []
        var asked = Set<TileKey>()
        func want(_ k: TileKey, _ prio: Double) {
            if inflight.contains(k) || !asked.insert(k).inserted { return }
            let q = s / levelScale(k.l), qx = (Double(k.i) + 0.5) * TILE_D, qy = (Double(k.j) + 0.5) * TILE_D
            let x = v.ox + q * (cos(v.th) * qx - sin(v.th) * qy) - w / 2
            let y = v.oy + q * (sin(v.th) * qx + cos(v.th) * qy) - h / 2
            wants.append((x * x + y * y + prio * 1e8, k))
        }
        /// Marks a tile as used; asks for it when it is missing or stale.
        func need(_ k: TileKey, _ prio: Double) {
            if let t = cache[k] { t.used = frameNo; if t.img.gen == sc.gen { return } }
            if !sc.isEmpty(k) { want(k, prio) }
        }

        each(L, v, pad: 0, limit: 600) { k in
            if sc.isEmpty(k) { return }
            need(k, 0)
            if let t = cache[k] {
                show(t, on: k, cam, alphas, rotOf)
            } else if fallback(k, cam, alphas, sc.baseLevel, rotOf) { fallbacks += 1 } else { holes += 1 }
        }
        // Prefetch: where the camera will be in 0.35 s, the next level while zooming, a coarse net.
        let lead = 0.35
        let ahead = View(s: s, th: v.th + clamp(vel.th * lead, -1, 1), ox: v.ox + vel.x * lead, oy: v.oy + vel.y * lead, w: w, h: h)
        each(L, ahead, pad: TILE_D * 0.5, limit: 400) { need($0, 1) }
        if abs(vel.ls) > 0.3 { each(vel.ls > 0 ? L + 1 : L - 1, v, pad: 0, limit: 200) { need($0, 2) } }
        for j in -1...0 { for i in -1...0 { need(TileKey(l: sc.baseLevel, i: i, j: j), -1) } }
        each(L - 4, v, pad: TILE_D * 0.5, limit: 50) { need($0, 1) }

        wants.sort { $0.d < $1.d }
        for x in wants {
            if inflight.count >= Self.workers * 2 { break }
            submit(sc, x.k)
        }
        for (k, sp) in sprites where sp.used != frameNo {
            sp.layer.removeFromSuperlayer()
            sprites[k] = nil
        }
        evict(sc)
        return !arrived.isEmpty
    }

    private func submit(_ sc: TileScene, _ k: TileKey) {
        inflight.insert(k)
        queue.addOperation { [weak self] in
            let r = autoreleasepool { renderTile(sc, k) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.inflight.remove(k)
                self.arrived.append(r)
                self.onReady()
            }
        }
    }

    /// Finished tiles enter a few per frame: every new image is a texture upload.
    private func install(_ sc: TileScene) {
        for r in arrived.prefix(Self.newPerFrame) {
            if let old = cache[r.key], old.img.gen >= r.gen { continue }
            if r.ms > 0 { lastJobMs = lastJobMs == 0 ? r.ms : lastJobMs * 0.7 + r.ms * 0.3 }
            let t = Tile(r)
            t.used = frameNo
            cache[r.key] = t
        }
        arrived.removeFirst(min(Self.newPerFrame, arrived.count))
    }

    /// Puts the part of tile t that covers tile dst on screen.
    private func show(_ t: Tile, on dst: TileKey, _ cam: CameraState, _ alphas: [Double], _ rotOf: (TimeMap) -> Double) {
        t.used = frameNo
        guard let img = t.img.main else { return }
        let src = t.img.key
        // Rect in pixels of the source level.
        var x = Double(src.i) * TILE_D, y = Double(src.j) * TILE_D, w = TILE_D, h = TILE_D
        if src != dst {
            let f = levelScale(src.l) / levelScale(dst.l)
            let x0 = max(x, Double(dst.i) * TILE_D * f), x1 = min(x + w, Double(dst.i + 1) * TILE_D * f)
            let y0 = max(y, Double(dst.j) * TILE_D * f), y1 = min(y + h, Double(dst.j + 1) * TILE_D * f)
            if x1 - x0 < 1e-6 || y1 - y0 < 1e-6 { return }
            x = x0; y = y0; w = x1 - x0; h = y1 - y0
        }
        let slot = Slot(src: src, dst: dst)
        let sp: Sprite
        if let e = sprites[slot] { sp = e } else {
            sp = Sprite()
            sp.layer.anchorPoint = .zero
            sprites[slot] = sp
            root.addSublayer(sp.layer)
        }
        sp.used = frameNo
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        if sp.tile !== t {
            sp.tile = t
            let part = CGRect(x: x / TILE_D - Double(src.i), y: y / TILE_D - Double(src.j), width: w / TILE_D, height: h / TILE_D)
            func fill(_ l: CALayer, _ im: CGImage) {
                l.anchorPoint = .zero
                l.bounds = bounds
                l.contentsRect = part
                l.contents = im
            }
            fill(sp.layer, img)
            sp.tiers.values.forEach { $0.removeFromSuperlayer() }
            sp.tiers.removeAll()
            for (n, im) in t.img.tiers.sorted(by: { $0.key > $1.key }) { // labels below ticks, as in the painter
                let l = CALayer()
                fill(l, im)
                sp.layer.addSublayer(l)
                sp.tiers[n] = l
            }
        }
        let k = cam.s / levelScale(src.l), th = cam.th + rotOf(t.img.tm)
        let a = k * cos(th), b = k * sin(th)
        sp.layer.setAffineTransform(CGAffineTransform(a: a, b: b, c: -b, d: a, tx: cam.ox + a * x - b * y, ty: cam.oy + b * x + a * y))
        for (n, l) in sp.tiers { l.opacity = Float(alphas[n]) }
    }

    /// Nothing ready for this tile: cover it with parts of coarser (or finer) tiles.
    private func fallback(_ k: TileKey, _ cam: CameraState, _ alphas: [Double], _ base: Int, _ rotOf: (TimeMap) -> Double) -> Bool {
        for l2 in [k.l - 1, k.l - 2, k.l + 1, k.l - 3, k.l - 4, k.l + 2, k.l - 5, k.l - 6, k.l - 7, k.l - 8, k.l - 10, k.l - 12, base] where l2 != k.l {
            let f = levelScale(l2) / levelScale(k.l)
            func lo(_ i: Int) -> Int { Int((Double(i) * f + 1e-9).rounded(.down)) }
            func hi(_ i: Int) -> Int { Int((Double(i + 1) * f - 1e-9).rounded(.down)) }
            var parts: [Tile] = []
            var ok = true
            for j in lo(k.j)...max(lo(k.j), hi(k.j)) { for i in lo(k.i)...max(lo(k.i), hi(k.i)) {
                if let t = cache[TileKey(l: l2, i: i, j: j)] { parts.append(t) } else if scene?.isEmpty(TileKey(l: l2, i: i, j: j)) != true { ok = false }
            } }
            if !ok || parts.isEmpty { continue }
            parts.forEach { show($0, on: k, cam, alphas, rotOf) }
            return true
        }
        return false
    }

    private func evict(_ sc: TileScene) {
        var total = cache.values.reduce(0) { $0 + $1.cost }
        if total <= Self.maxImages && cache.count <= 600 { return }
        func dist(_ l: Int) -> Int { (level - 4...level + 1).contains(l) ? 0 : abs(l - level) }
        let cand = cache.filter { $0.value.used < frameNo && $0.key.l != sc.baseLevel }
            .sorted { (dist($1.key.l), $0.value.used) < (dist($0.key.l), $1.value.used) }
        for (k, t) in cand {
            if total <= Self.maxImages && cache.count <= 600 { break }
            total -= t.cost
            cache[k] = nil
        }
    }
}
