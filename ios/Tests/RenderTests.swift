import XCTest
@testable import CircularCalendar

final class RenderTests: XCTestCase {
    static let w = 1640, h = 2360
    private let now = Civil.at(2026, 6, 15, 12)

    private func scene(_ preset: Int, stress: Bool = false, flip: Double = 0) -> TileScene {
        var s = WheelSettings()
        s.design = PRESETS[preset].design
        let tm = TimeMap(now: now, s)
        let ev = stress ? buildStressEvents(now: now) : buildMockEvents(now: now)
        return TileScene(gen: 1, w: Double(Self.w), h: Double(Self.h), settings: s, look: Look(s.design), tm: tm,
                         events: EventIndex(buildEventBands(ev, year: tm.year, nowFrac: tm.nowFrac, largeOnTop: true)), flip: flip, density: 2)
    }

    private func pixels(_ c: CGContext) -> [UInt8] {
        let n = c.bytesPerRow * c.height
        return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: n))
    }

    private func attach(_ c: CGContext, _ name: String) {
        let a = XCTAttachment(image: UIImage(cgImage: c.makeImage()!))
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The seam test (tools/seam.sh): a frame made of tiles vs one drawn in a single pass.
    func testTilesMatchTheReferenceFrame() {
        let W = 1024, H = 1024
        for preset in PRESETS.indices {
            let sc = scene(preset), g = WheelGeom(sc.w, sc.h)
            for (level, secs, rf) in [(0, 0.0, 0.0), (5, 0.0, 0.8), (9, 86400.0 * 40, 0.9), (13, 0.0, 0.95), (18, -86400.0 * 180, 0.95), (30, 0.0, 0.97), (38, 0.0, 0.97)] {
                let s = levelScale(level)
                let a = sc.tm.angleOf(sc.tm.nowFrac + secs / sc.tm.totalSec)
                // Whole-pixel camera, so that tiles land exactly on the pixel grid.
                let ox = (Double(W) / 2 - cos(a) * g.outerR * rf * s).rounded(), oy = (Double(H) / 2 - sin(a) * g.outerR * rf * s).rounded()

                let ref = makeContext(W, H)
                ref.translateBy(x: Double(W) / 2, y: Double(H) / 2)
                ref.scaleBy(x: s, y: s)
                let origin = (g.cx + (Double(W) / 2 - ox) / s, g.cy + (Double(H) / 2 - oy) / s)
                let lod = computeLod(0, 0, Double(W), Double(H), origin: origin, th: 0, s: s, ox: ox, oy: oy, density: 2)
                WheelPainter(ref, w: sc.w, h: sc.h, tm: sc.tm, settings: sc.settings, look: sc.look, events: sc.events, lod: lod).draw()

                let til = makeContext(W, H)
                for j in Int((-oy / TILE_D).rounded(.down))...Int(((Double(H) - oy) / TILE_D).rounded(.down)) {
                    for i in Int((-ox / TILE_D).rounded(.down))...Int(((Double(W) - ox) / TILE_D).rounded(.down)) {
                        let t = renderTile(sc, TileKey(l: level, i: i, j: j))
                        func put(_ im: CGImage, _ alpha: Double) {
                            til.saveGState()
                            til.setAlpha(alpha)
                            til.translateBy(x: ox + Double(i) * TILE_D, y: oy + Double(j + 1) * TILE_D)
                            til.scaleBy(x: 1, y: -1)
                            til.draw(im, in: CGRect(x: 0, y: 0, width: TILE_D, height: TILE_D))
                            til.restoreGState()
                        }
                        if let m = t.main { put(m, 1) }
                        for (n, im) in t.tiers.sorted(by: { $0.key > $1.key }) { put(im, tierVis(n, s, g.outerR, sc.tm.totalSec)) }
                    }
                }
                let p = pixels(ref), q = pixels(til)
                var bad = 0, inked = 0
                for k in stride(from: 0, to: p.count, by: 4) {
                    let d = max(abs(Int(p[k]) - Int(q[k])), abs(Int(p[k + 1]) - Int(q[k + 1])), abs(Int(p[k + 2]) - Int(q[k + 2])))
                    if d > 40 { bad += 1 }
                    if p[k + 3] > 0 { inked += 1 }
                }
                let name = "\(PRESETS[preset].design.preset)_L\(level)"
                print("SEAM \(name) bad=\(bad) inked=\(inked)")
                XCTAssertGreaterThan(inked, W * H / 20, "\(name): empty frame")
                XCTAssertLessThan(bad, W * H / 1000, "\(name): tiles differ from the reference")
                if bad >= W * H / 1000 { attach(ref, name + "_ref"); attach(til, name + "_tiles") }
            }
        }
    }

    /// Time to draw one tile with ~2000 events; printed for comparison between builds.
    func testTileSpeed() {
        for (name, stress) in [("mock", false), ("stress", true)] {
            for preset in [0, 1, 4] {
                let sc = scene(preset, stress: stress), g = WheelGeom(sc.w, sc.h)
                for level in [1, 5, 9, 17] {
                    let r = g.outerR * 0.93 * levelScale(level)
                    var ms: [Double] = []
                    for k in 0..<16 {
                        let a = Double(k) / 16 * 2 * .pi
                        let key = TileKey(l: level, i: Int((cos(a) * r / TILE_D).rounded(.down)), j: Int((sin(a) * r / TILE_D).rounded(.down)))
                        ms.append(renderTile(sc, key).ms)
                    }
                    ms.sort()
                    print(String(format: "TILE %@ preset=%d L=%d median=%.1f max=%.1f ms", name, preset, level, ms[8], ms[15]))
                    XCTAssertLessThan(ms[8], 150)
                }
            }
        }
    }
}
