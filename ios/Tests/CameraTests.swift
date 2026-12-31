import XCTest
@testable import CircularCalendar

/// Gestures with exact timestamps, same cases as the Android `gest` hook.
final class CameraTests: XCTestCase {
    private var c: WheelCamera!

    override func setUp() {
        let tm = TimeMap(now: Civil.at(2026, 6, 15, 12), WheelSettings())
        c = WheelCamera(timeMap: { tm })
        c.resize(1640, 2360)
    }

    private func settle() {
        var n = 0
        while c.step(1.0 / 120) { n += 1; XCTAssertLessThan(n, 5000, "physics never stops"); if n >= 5000 { return } }
    }
    private func tap(_ x: Double, _ y: Double, _ t: Double) {
        c.touchDown([Touch(id: 1, x: x, y: y)], t)
        c.touchUp([], x: x, y: y, t + 0.06)
    }
    private func drag(_ pts: [(Double, Double)], _ t: Double, dt: Double = 0.008, hold: Double = 0) {
        c.touchDown([Touch(id: 1, x: pts[0].0, y: pts[0].1)], t)
        for (i, p) in pts.enumerated() { c.touchMove([Touch(id: 1, x: p.0, y: p.1)], t + Double(i) * dt) }
        c.touchUp([], x: pts.last!.0, y: pts.last!.1, t + Double(pts.count - 1) * dt + hold)
    }
    /// Points along the ring, step radians apart.
    private func ring(_ r: Double, _ step: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for i in 0...30 {
            let a: Double = Double(i) * step
            out.append((820.0 + r * cos(a), 1180.0 + r * sin(a)))
        }
        return out
    }
    private func line(_ n: Int, dx: Double = 0, dy: Double = 0, from: (Double, Double)) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for i in 0...n { out.append((from.0 + Double(i) * dx, from.1 + Double(i) * dy)) }
        return out
    }
    /// Two fingers around (x, y): spread ×k and turn by deg.
    private func pinch(_ k: Double, _ deg: Double, _ x: Double = 700, _ y: Double = 900) {
        func at(_ u: Double) -> [Touch] {
            let r = 150 * (1 + (k - 1) * u), a = deg * u * .pi / 180
            return [Touch(id: 1, x: x - r * cos(a), y: y - r * sin(a)), Touch(id: 2, x: x + r * cos(a), y: y + r * sin(a))]
        }
        c.touchDown([at(0)[0]], 10)
        c.touchDown(at(0), 10.01)
        for i in 1...40 { c.touchMove(at(Double(i) / 40), 10.01 + Double(i) * 0.016); c.step(0.016) }
        c.touchUp([at(1)[0]], x: 0, y: 0, 11)
        c.touchUp([], x: at(1)[0].x, y: at(1)[0].y, 11.01)
        settle()
    }

    func testDoubleTapZoomsTwiceKeepingThePoint() {
        let x = 1100.0, y = 1500.0
        let before = ((x - c.cam.ox) / c.cam.s, (y - c.cam.oy) / c.cam.s)
        tap(x, y, 1); tap(x, y, 1.18); settle()
        XCTAssertEqual(c.cam.s, 2, accuracy: 1e-3)
        XCTAssertEqual((x - c.cam.ox) / c.cam.s, before.0, accuracy: 0.5)
        XCTAssertEqual((y - c.cam.oy) / c.cam.s, before.1, accuracy: 0.5)
    }

    func testTripleTapResets() {
        c.cam = CameraState(s: 5, th: 1, ox: 300, oy: 400)
        tap(900, 900, 1); tap(900, 900, 1.18); tap(900, 900, 1.36); settle()
        XCTAssertEqual(c.cam.s, 1, accuracy: 1e-6)
        XCTAssertEqual(c.cam.ox, 820, accuracy: 0.01)
        XCTAssertEqual(c.cam.oy, 1180, accuracy: 0.01)
        XCTAssertEqual(wrapPi(c.cam.th), 0, accuracy: 1e-6)
    }

    func testDoubleTapAndDragZoomsWithOneFinger() {
        tap(900, 900, 1)
        drag(line(45, dy: 8, from: (900, 900)), 1.18, hold: 0.2) // 360 px = 180 pt
        settle()
        XCTAssertEqual(c.cam.s, 2, accuracy: 0.12)
    }

    func testTwoFingerTapZoomsOut() {
        c.cam.s = 4
        let two = [Touch(id: 1, x: 700, y: 900), Touch(id: 2, x: 1000, y: 900)]
        c.touchDown([two[0]], 1); c.touchDown(two, 1.02)
        c.touchUp([two[0]], x: 1000, y: 900, 1.1); c.touchUp([], x: 700, y: 900, 1.11)
        settle()
        XCTAssertEqual(c.cam.s, 2, accuracy: 1e-3)
    }

    func testPinchWithSlightTwistDoesNotRotate() {
        pinch(2, 5)
        XCTAssertEqual(c.cam.s, 2, accuracy: 0.02)
        XCTAssertEqual(c.cam.th, 0)
    }

    func testDeliberateRotationCatchesUpWithFingers() {
        pinch(1, 40)
        XCTAssertEqual(c.cam.th * 180 / .pi, 40, accuracy: 0.5)
    }

    func testRingDragRotatesAndHoleDragPans() {
        let r = c.geom.outerR * 0.8
        drag(ring(r, 0.01), 1, hold: 0.3)
        settle()
        // The first 10 pt decide between turning and panning and are not applied (same on Android).
        let lost = 10 * c.density / r + 0.011
        XCTAssertLessThanOrEqual(c.cam.th, 0.3 + 1e-6)
        XCTAssertGreaterThan(c.cam.th, 0.3 - lost)
        XCTAssertEqual(c.cam.ox, 820, accuracy: 1e-6)
        let th = c.cam.th
        drag(line(30, dx: 4, from: (820, 1180)), 5, hold: 0.3)
        settle()
        XCTAssertEqual(c.cam.th, th)
        XCTAssertGreaterThan(c.cam.ox, 900)
    }

    func testFlingHasInertiaAndHeldFingerDoesNot() {
        func spin(hold: Double, _ t: Double) -> Double {
            c.cam = CameraState(ox: 820, oy: 1180)
            let r = c.geom.outerR * 0.8
            drag(ring(r, 0.02), t, hold: hold)
            let released = c.cam.th
            settle()
            return c.cam.th - released
        }
        XCTAssertGreaterThan(spin(hold: 0, 1), 0.2)
        XCTAssertLessThan(abs(spin(hold: 0.3, 5)), 0.01)
    }

    func testZoomLimitsSpringBack() {
        for (start, k) in [(WheelCamera.maxS * 0.9, 3.0), (WheelCamera.minS * 1.1, 0.3)] {
            c.cam = CameraState(s: start, ox: 820, oy: 1180)
            pinch(k, 0)
            XCTAssertGreaterThanOrEqual(c.cam.s, WheelCamera.minS * 0.999)
            XCTAssertLessThanOrEqual(c.cam.s, WheelCamera.maxS * 1.001)
        }
    }

    func testWheelCannotBeLost() {
        for i in 0..<20 { drag(line(20, dx: 40, from: (820, 1180)), Double(i) * 2) ; settle() }
        XCTAssertLessThan(c.boundsCorrection().over, 1)
        XCTAssertTrue(c.cam.ox.isFinite)
    }

    /// The result must not depend on the refresh rate.
    func testPhysicsIsFrameRateIndependent() {
        func run(_ hz: Double) -> Double {
            setUp()
            tap(1100, 1500, 1); tap(1100, 1500, 1.18)
            for _ in 0..<Int(hz / 10) { c.step(1 / hz) }
            return c.cam.s
        }
        XCTAssertEqual(run(60), run(120), accuracy: 0.03)
    }

    func testRandomTouchesNeverBreakTheCamera() {
        var rnd = SeededRandom(42)
        var down: [Touch] = []
        var t = 0.0
        for i in 0..<30000 {
            t += rnd.next() * 0.03
            let k = rnd.next(), x = rnd.next() * 1640, y = rnd.next() * 2360
            if down.isEmpty || (k < 0.08 && down.count < 4) { down.append(Touch(id: i, x: x, y: y)); c.touchDown(down, t) }
            else if k < 0.2 { let u = down.remove(at: Int(rnd.next() * Double(down.count))); c.touchUp(down, x: u.x, y: u.y, t) }
            else if k < 0.205 { down.removeAll(); c.touchCancel() }
            else { down = down.map { Touch(id: $0.id, x: $0.x + (rnd.next() - 0.5) * 90, y: $0.y + (rnd.next() - 0.5) * 90) }; c.touchMove(down, t) }
            c.step(0.008)
            XCTAssertTrue(c.cam.s.isFinite && c.cam.s > 0 && c.cam.ox.isFinite && c.cam.oy.isFinite && c.cam.th.isFinite)
        }
        if !down.isEmpty { c.touchCancel() }
        settle()
        XCTAssertLessThan(c.boundsCorrection().over, 1)
    }
}
