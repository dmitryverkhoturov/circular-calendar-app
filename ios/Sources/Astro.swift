import Foundation

// Port of Astro.kt: JPL "Approximate Positions of the Major Planets" (1800–2050),
// a simplified Moon, and TimeMap — time of year ↔ angle on the wheel.

let AU_KM = 149_597_870.7
private let DEG = Double.pi / 180

final class Planet {
    struct Elements {
        let a, e, inc, node, argPeri, lMean: Double
        var peri: Double { node + argPeri }
    }
    struct Orbit { let el: Elements; let lambda: Double; let r: Double }

    let name: String
    let radiusKm: Double
    let color: UInt32
    let nightColor: UInt32
    private let el: [Double]
    private let rate: [Double]

    init(_ name: String, _ radiusKm: Double, _ color: UInt32, _ night: UInt32, _ el: [Double], _ rate: [Double]) {
        self.name = name; self.radiusKm = radiusKm; self.color = color; nightColor = night
        self.el = el; self.rate = rate
    }

    func elements(_ jd: Double) -> Elements {
        let t = (jd - 2451545.0) / 36525.0
        let node = (el[5] + rate[5] * t) * DEG
        let argPeri = (el[4] + rate[4] * t) * DEG - node
        return Elements(a: el[0] + rate[0] * t, e: el[1] + rate[1] * t, inc: (el[2] + rate[2] * t) * DEG,
                        node: node, argPeri: argPeri, lMean: (el[3] + rate[3] * t) * DEG)
    }

    /// Orbit point at true anomaly nu, projected on the ecliptic, AU.
    func pointAt(_ o: Elements, _ nu: Double) -> (x: Double, y: Double) {
        let r = o.a * (1 - o.e * o.e) / (1 + o.e * cos(nu))
        let u = o.argPeri + nu
        let cu = cos(u), su = sin(u), cn = cos(o.node), sn = sin(o.node), ci = cos(o.inc)
        return (r * (cn * cu - sn * su * ci), r * (sn * cu + cn * su * ci))
    }

    /// Heliocentric position; lambda is NOT wrapped.
    func at(_ jd: Double) -> Orbit {
        let o = elements(jd)
        let m = wrapPi(o.lMean - o.peri)
        let ea = Astro.solveKepler(m, o.e)
        let nu = 2 * atan2(sqrt(1 + o.e) * sin(ea / 2), sqrt(1 - o.e) * cos(ea / 2))
        let p = pointAt(o, nu)
        let lam = o.lMean + wrapPi(atan2(p.y, p.x) - o.lMean)
        return Orbit(el: o, lambda: lam, r: hypot(p.x, p.y))
    }
}

enum Astro {
    static func jd(_ t: LocalSec) -> Double { Civil.utc(t) / 86400 + 2440587.5 }

    static func solveKepler(_ m: Double, _ e: Double) -> Double {
        var ea = m + e * sin(m)
        for _ in 0..<8 { ea -= (ea - e * sin(ea) - m) / (1 - e * cos(ea)) }
        return ea
    }

    static let mercury = Planet("Mercury", 2439.7, 0xFFA8A49C, 0xFF2A2826,
        [0.38709927, 0.20563593, 7.00497902, 252.25032350, 77.45779628, 48.33076593],
        [0.00000037, 0.00001906, -0.00594749, 149472.67411175, 0.16047689, -0.12534081])
    static let venus = Planet("Venus", 6051.8, 0xFFEBD9A8, 0xFF3A3326,
        [0.72333566, 0.00677672, 3.39467605, 181.97909950, 131.60246718, 76.67984255],
        [0.00000390, -0.00004107, -0.00078890, 58517.81538729, 0.00268329, -0.27769418])
    static let earth = Planet("Earth", 6371.0, 0xFF3D7FE0, 0xFF0D1A33,
        [1.00000261, 0.01671123, -0.00001531, 100.46457166, 102.93768193, 0.0],
        [0.00000562, -0.00004392, -0.01294668, 35999.37244981, 0.32327364, 0.0])
    static let mars = Planet("Mars", 3389.5, 0xFFD0603A, 0xFF2E1610,
        [1.52371034, 0.09339410, 1.84969142, -4.55343205, -23.94362959, 49.55953891],
        [0.00001847, 0.00007882, -0.00813131, 19140.30268499, 0.44441088, -0.29257343])
    static let jupiter = Planet("Jupiter", 69911.0, 0xFFD9B98E, 0xFF332A20,
        [5.20288700, 0.04838624, 1.30439695, 34.39644051, 14.72847983, 100.47390909],
        [-0.00011607, -0.00013253, -0.00183714, 3034.74612775, 0.21252668, 0.20469106])
    static let saturn = Planet("Saturn", 58232.0, 0xFFE6D3A0, 0xFF332E22,
        [9.53667594, 0.05386179, 2.48599187, 49.95424423, 92.59887831, 113.66242448],
        [-0.00125060, -0.00050991, 0.00193609, 1222.49362201, -0.41897216, -0.28867794])
    static let uranus = Planet("Uranus", 25362.0, 0xFFA6DCE3, 0xFF1E3033,
        [19.18916464, 0.04725744, 0.77263783, 313.23810451, 170.95427630, 74.01692503],
        [-0.00196176, -0.00004397, -0.00242939, 428.48202785, 0.40805281, 0.04240589])
    static let neptune = Planet("Neptune", 24622.0, 0xFF5B7FE6, 0xFF121A33,
        [30.06992276, 0.00859048, 1.77004347, -55.12002969, 44.96476227, 131.78422574],
        [0.00026291, 0.00005105, 0.00035372, 218.45945325, -0.32241464, -0.05010030])

    static let others = [mercury, venus, mars, jupiter, saturn, uranus, neptune]
    static let sunRadiusKm = 695_700.0
    static let moonRadiusKm = 1737.4

    /// Moon: geocentric ecliptic longitude (rad) and distance (km).
    static func moon(_ jd: Double) -> (lambda: Double, km: Double) {
        let d = jd - 2451545.0
        let l = (218.316 + 13.176396 * d) * DEG
        let m = (134.963 + 13.064993 * d) * DEG
        let ms = (357.529 + 0.98560028 * d) * DEG
        let dd = (297.850 + 12.190749 * d) * DEG
        var corr = 6.289 * sin(m) + 1.274 * sin(2 * dd - m)
        corr += 0.658 * sin(2 * dd) - 0.186 * sin(ms) + 0.214 * sin(2 * m)
        var dist = 385001.0 - 20905.0 * cos(m)
        dist -= 3699.0 * cos(2 * dd - m) + 2956.0 * cos(2 * dd)
        return (l + corr * DEG, dist)
    }
}

/// Time of year ↔ angle. frac: 0..1 this year, 1..2 next year, negative — previous.
final class TimeMap {
    let year: Int
    let yearStart: LocalSec
    let totalSec: Double
    let totalDays: Int
    let nowFrac: Double
    let refFrac: Double
    let dir: Double
    let anchor: Double
    let kepler: Bool
    let arrowMoves: Bool
    let jdNow: Double
    let earthNow: Planet.Orbit
    let earthDistAu: Double
    private(set) var nowAngle = 0.0

    private let jd0: Double
    private let lam0: Double
    private let keplerScale: Double
    private var refK = 0.0

    init(now: LocalSec, counterClockwise: Bool, nowAtBottom: Bool, kepler: Bool, arrowMoves: Bool = false) {
        year = Civil.year(now)
        yearStart = Civil.at(year, 1, 1)
        totalSec = Civil.at(year + 1, 1, 1) - yearStart
        totalDays = Int(totalSec / 86400 + 0.5)
        nowFrac = (now - yearStart) / totalSec
        refFrac = arrowMoves ? 0 : nowFrac
        dir = counterClockwise ? 1 : -1
        anchor = nowAtBottom ? .pi / 2 : -.pi / 2
        self.kepler = kepler
        self.arrowMoves = arrowMoves
        jd0 = Astro.jd(yearStart)
        let diy = totalSec / 86400
        lam0 = Astro.earth.at(jd0).lambda
        keplerScale = 2 * .pi / (Astro.earth.at(jd0 + diy).lambda - lam0)
        jdNow = jd0 + nowFrac * diy
        earthNow = Astro.earth.at(jdNow)
        earthDistAu = kepler ? earthNow.r : 1
        refK = k(refFrac)
        nowAngle = angleOf(nowFrac)
    }

    convenience init(now: LocalSec, _ s: WheelSettings) {
        self.init(now: now, counterClockwise: s.counterClockwise, nowAtBottom: s.nowAtBottom,
                  kepler: s.keplerOrbit, arrowMoves: s.arrowMoves)
    }

    private func k(_ f: Double) -> Double {
        kepler ? (Astro.earth.at(jd0 + f * totalSec / 86400).lambda - lam0) * keplerScale : 2 * .pi * f
    }

    func fracOf(_ t: LocalSec) -> Double { (t - yearStart) / totalSec }
    func offsetOf(_ f: Double) -> Double { k(f) - refK }
    func angleOf(_ f: Double) -> Double { anchor - dir * offsetOf(f) }

    func fracOfAngle(_ a: Double) -> Double {
        let off = dir * (anchor - a)
        var f = refFrac + off / (2 * .pi)
        if !kepler { return f }
        for _ in 0..<4 {
            let g = offsetOf(f) - off
            let d = (offsetOf(f + 1e-4) - offsetOf(f)) / 1e-4
            f -= g / d
        }
        return f
    }

    func spaceAngle(_ lam: Double) -> Double { nowAngle - dir * (lam - earthNow.lambda) }
    func lamOfAngle(_ a: Double) -> Double { earthNow.lambda + dir * (nowAngle - a) }
}
