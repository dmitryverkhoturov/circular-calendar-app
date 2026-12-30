import Foundation

// Camera, gestures and physics. Port of the logic in WheelView.kt, free of UIKit so that
// tests can feed touches with exact timestamps. Screen = o + s·R(th)·(p − C), pixels, seconds.

struct Touch: Equatable { let id: Int; let x, y: Double }

final class WheelCamera {
    var cam = CameraState()
    var motion = MotionSettings()
    var density = 2.0
    private(set) var w = 0.0, h = 0.0
    var holeR = 0.3                       // hole radius, share of outerR
    var timeMap: () -> TimeMap
    static let minS = 0.025, maxS = 1_000_000.0
    private let lnMin = log(minS), lnMax = log(maxS)

    init(timeMap: @escaping () -> TimeMap) { self.timeMap = timeMap }

    var geom: WheelGeom { WheelGeom(w, h) }

    // ── Camera operations ────────────────────────────────────────────────────

    func panBy(_ dx: Double, _ dy: Double) { cam.ox += dx; cam.oy += dy }
    func rotateAbout(_ rad: Double, _ px: Double, _ py: Double) {
        let c = cos(rad), s = sin(rad), dx = cam.ox - px, dy = cam.oy - py
        cam.ox = px + c * dx - s * dy
        cam.oy = py + s * dx + c * dy
        cam.th += rad
    }
    func zoomAbout(_ f: Double, _ px: Double, _ py: Double) {
        cam.ox = px + f * (cam.ox - px)
        cam.oy = py + f * (cam.oy - py)
        cam.s *= f
    }

    /// How far the wheel (or the nearest planet) is out of bounds, and where to push it back.
    func boundsCorrection() -> (over: Double, x: Double, y: Double) {
        if w <= 0 { return (0, 0, 0) }
        let g = geom, m = 0.15 * min(w, h)
        var best = Double.infinity, bx = 0.0, by = 0.0
        func ok(_ cx: Double, _ cy: Double, _ r: Double) -> Bool {
            let dx = clamp(cx, m, w - m) - cx, dy = clamp(cy, m, h - m) - cy
            let d = hypot(dx, dy)
            if d <= r { return true }
            if d - r < best { best = d - r; bx = dx * (d - r) / d; by = dy * (d - r) / d }
            return false
        }
        if ok(cam.ox, cam.oy, g.keepR * cam.s) { return (0, 0, 0) }
        let tm = timeMap(), au = g.tipR * cam.s
        for p in Astro.others {
            let o = p.at(tm.jdNow), a = tm.spaceAngle(o.lambda) + cam.th
            if ok(cam.ox + cos(a) * o.r * au, cam.oy + sin(a) * o.r * au, au * p.radiusKm / AU_KM) { return (0, 0, 0) }
        }
        return (best, bx, by)
    }

    func panRubber(_ dx: Double, _ dy: Double) {
        let c = boundsCorrection()
        var ddx = dx, ddy = dy
        if c.over > 0 {
            let nx = -c.x / c.over, ny = -c.y / c.over, comp = dx * nx + dy * ny
            if comp > 0 {
                let q = 1 + c.over / (0.3 * min(w, h)), f = 1 / (q * q)
                ddx -= nx * comp * (1 - f); ddy -= ny * comp * (1 - f)
            }
        }
        panBy(ddx, ddy)
    }

    @discardableResult
    func zoomRubber(_ f: Double, _ px: Double, _ py: Double) -> Double {
        var d = log(f)
        let cur = log(cam.s)
        func soft(_ inside: Double, _ over: Double) -> Double {
            let q = 1 + over / 0.3
            return inside + (d - inside) / (q * q)
        }
        if d > 0 && cur + d > lnMax { d = soft(max(0, lnMax - cur), max(0, cur - lnMax)) }
        else if d < 0 && cur + d < lnMin { d = soft(min(0, lnMin - cur), max(0, lnMin - cur)) }
        zoomAbout(exp(d), px, py)
        return d
    }

    func resize(_ nw: Double, _ nh: Double) {
        if w <= 0 { cam.ox = nw / 2; cam.oy = nh / 2 } else {
            // Keep the content under the screen centre when the window changes size.
            let k = min(nw, nh) / min(w, h)
            cam.ox = nw / 2 + (cam.ox - w / 2) * k
            cam.oy = nh / 2 + (cam.oy - h / 2) * k
        }
        w = nw; h = nh
        snapIntoBounds()
    }

    func snapIntoBounds() {
        if !cam.s.isFinite || !cam.ox.isFinite || !cam.oy.isFinite || !cam.th.isFinite || cam.s <= 0 {
            cam = CameraState(ox: w / 2, oy: h / 2)
        }
        let cs = clamp(cam.s, Self.minS, Self.maxS)
        if cs != cam.s { zoomAbout(cs / cam.s, w / 2, h / 2) }
        let c = boundsCorrection()
        if c.over > 0 { panBy(c.x, c.y) }
    }

    /// Look at a point: secs from now, rf — share of outerR, th — rotation.
    func look(zoom: Double, secs: Double, rf: Double, th: Double) {
        stop()
        let tm = timeMap(), a = tm.angleOf(tm.nowFrac + secs / tm.totalSec), r = geom.outerR * rf
        cam = CameraState(s: zoom, th: th, ox: w / 2 - zoom * cos(a + th) * r, oy: h / 2 - zoom * sin(a + th) * r)
    }

    // ── Physics ──────────────────────────────────────────────────────────────

    private var vRot = 0.0, rotPivotWheel = true, rotPx = 0.0, rotPy = 0.0, rotR = 300.0
    private var vPanX = 0.0, vPanY = 0.0, vZoom = 0.0, zoomFx = 0.0, zoomFy = 0.0
    private var zoomTarget: Double?
    private var resetTarget: Double?
    private var rsV = [0.0, 0.0, 0.0, 0.0]
    private var rotBacklog = 0.0
    private(set) var running = false
    private(set) var touching = false

    func stop() {
        running = false; rotBacklog = 0
        vRot = 0; vPanX = 0; vPanY = 0; vZoom = 0
        zoomTarget = nil; resetTarget = nil
    }

    private func spring(_ x: Double, _ t: Double, _ v: Double, _ dt: Double, _ z: Double) -> Double {
        let k = motion.spring
        return v + (-k * k * (x - t) - 2 * z * k * v) * dt
    }

    /// Advance by dt seconds. Returns true while something still moves.
    @discardableResult
    func step(_ dt0: Double) -> Bool {
        guard running else { return false }
        // Springs are integrated in small steps: stable at any frame rate.
        var left = clamp(dt0, 0, 0.05)
        var active = true
        while left > 1e-9 && active {
            let dt = min(left, 1.0 / 120)
            active = substep(dt)
            left -= dt
        }
        if !active { running = false }
        return active
    }

    private func substep(_ dt: Double) -> Bool {
        if rotBacklog != 0 {
            var part = rotBacklog * (1 - exp(-motion.rotCatchUp * dt))
            if abs(rotBacklog - part) * rotR < 0.3 { part = rotBacklog }
            rotateAbout(part, rotPx, rotPy)
            rotBacklog -= part
        }
        if touching { return rotBacklog != 0 }
        let fr = motion.friction, z = motion.damping

        if let thT = resetTarget {
            let g = geom
            var x = [log(cam.s), cam.th, cam.ox, cam.oy]
            let t = [0, thT, g.cx, g.cy]
            var done = true
            for i in 0..<4 {
                rsV[i] = spring(x[i], t[i], rsV[i], dt, max(z, 0.9))
                x[i] += rsV[i] * dt
                let tol = i >= 2 ? 0.3 : 1e-3
                if abs(x[i] - t[i]) > tol || abs(rsV[i]) > tol * 4 { done = false }
            }
            if done { x = t; resetTarget = nil }
            cam = CameraState(s: exp(x[0]), th: x[1], ox: x[2], oy: x[3])
            return !done
        }
        var active = rotBacklog != 0
        if vRot != 0 {
            rotateAbout(vRot * dt, rotPivotWheel ? cam.ox : rotPx, rotPivotWheel ? cam.oy : rotPy)
            vRot *= exp(-fr * dt)
            if abs(vRot) * rotR < 6 { vRot = 0 } else { active = true }
        }
        let lnS = log(cam.s)
        if zoomTarget == nil && (lnS > lnMax + 1e-6 || lnS < lnMin - 1e-6) { zoomTarget = clamp(lnS, lnMin, lnMax) }
        if let t = zoomTarget {
            vZoom = spring(lnS, t, vZoom, dt, z)
            zoomAbout(exp(vZoom * dt), zoomFx, zoomFy)
            let after = log(cam.s)
            if abs(after - t) < 2e-4 && abs(vZoom) < 2e-3 {
                zoomAbout(exp(t - after), zoomFx, zoomFy)
                vZoom = 0; zoomTarget = nil
            } else { active = true }
        } else if vZoom != 0 {
            zoomAbout(exp(vZoom * dt), zoomFx, zoomFy)
            vZoom *= exp(-fr * dt)
            if abs(vZoom) < 0.02 { vZoom = 0 } else { active = true }
        }
        let c = boundsCorrection()
        if c.over > 0.3 {
            let k = motion.spring
            vPanX += (k * k * c.x - 2 * k * vPanX) * dt
            vPanY += (k * k * c.y - 2 * k * vPanY) * dt
            panBy(vPanX * dt, vPanY * dt)
            active = true
        } else if vPanX != 0 || vPanY != 0 {
            panBy(vPanX * dt, vPanY * dt)
            let k = exp(-fr * dt)
            vPanX *= k; vPanY *= k
            if hypot(vPanX, vPanY) < 12 { vPanX = 0; vPanY = 0 } else { active = true }
        }
        return active
    }

    func animateZoom(_ dLn: Double, _ x: Double, _ y: Double) {
        stop()
        zoomTarget = clamp(log(cam.s) + dLn, lnMin, lnMax)
        zoomFx = x; zoomFy = y
        running = true
    }

    func animateReset() {
        stop()
        let tm = timeMap()
        rsV = [0, 0, 0, 0]
        resetTarget = cam.th + wrapPi(tm.anchor - tm.nowAngle - cam.th)
        running = true
    }

    /// Mouse wheel / trackpad: f — zoom factor at the pointer.
    func wheelZoom(_ f: Double, _ x: Double, _ y: Double) {
        stop()
        zoomRubber(f, x, y)
        zoomFx = x; zoomFy = y
        running = true
    }
    func trackpadPan(_ dx: Double, _ dy: Double) { stop(); panRubber(dx, dy); running = true }
    func trackpadRotate(_ rad: Double, _ x: Double, _ y: Double) { stop(); rotateAbout(rad, x, y); running = true }

    // ── Fling speed: samples of accumulated motion over the last 90 ms ───────

    private var samples: [(t: Double, v: [Double])] = []
    private var cum = [0.0, 0.0, 0.0, 0.0] // rot, x, y, ln zoom

    private func push(_ t: Double) {
        samples.append((t, cum))
        if samples.count > 48 { samples.removeFirst(24) }
    }
    private func velocity(_ t: Double) -> [Double] {
        guard let last = samples.last, let first = samples.first(where: { t - $0.t <= 0.09 }), first.t < last.t else { return [0, 0, 0, 0] }
        let dt = max(t - first.t, 0.016)
        return (0..<4).map { (last.v[$0] - first.v[$0]) / dt }
    }

    // ── Gestures ─────────────────────────────────────────────────────────────

    private enum Mode { case undecided, rotate, pan, centerPending, qsPending, qs, triplePending, multi }
    private var mode = Mode.undecided
    private var slop: Double { 8 * density }
    private var downOnRing = true
    private var accTan = 0.0, accRad = 0.0, lastX = 0.0, lastY = 0.0
    private var downT = 0.0, downX = 0.0, downY = 0.0, maxMove = 0.0
    private var multiSeen = false, caught = false
    private var tapCount = 0, tapT = -10.0, tapX = 0.0, tapY = 0.0
    private var carRot = 0.0, carPivot = true, carX = 0.0, carY = 0.0
    private var twoTap = false, twoT = 0.0, twoX = 0.0, twoY = 0.0, twoSpan = 0.0
    private var p1 = Touch(id: -1, x: 0, y: 0), p2 = Touch(id: -1, x: 0, y: 0)
    private var pairRot = 0.0, pairLn = 0.0, rotUnlocked = false
    private var pinchVel: [Double]?, pinchUpT = 0.0

    /// A finger went down; all — every finger on the screen including the new one, oldest first.
    func touchDown(_ all: [Touch], _ t: Double) {
        if all.count == 1 { firstDown(all[0], t) } else if all.count >= 2 {
            multiSeen = true
            twoTap = false
            if all.count == 2 {
                if t - downT < 0.25 && maxMove < slop && !caught {
                    twoTap = true; twoT = t
                    twoX = (all[0].x + all[1].x) / 2; twoY = (all[0].y + all[1].y) / 2
                    twoSpan = hypot(all[0].x - all[1].x, all[0].y - all[1].y)
                }
                pairRot = 0; pairLn = 0; rotUnlocked = motion.rotThreshold <= 0
            }
            mode = .multi
            p1 = all[0]; p2 = all[1]
            pinchVel = nil
            samples.removeAll(); push(t)
        }
    }

    private func firstDown(_ p: Touch, _ t: Double) {
        let wasMoving = running && zoomTarget == nil && resetTarget == nil && (abs(vRot) * rotR > 150 || hypot(vPanX, vPanY) > 150)
        carRot = wasMoving ? vRot : 0; carPivot = rotPivotWheel
        carX = wasMoving ? vPanX : 0; carY = wasMoving ? vPanY : 0
        stop()
        touching = true
        caught = wasMoving
        downT = t; downX = p.x; downY = p.y; lastX = p.x; lastY = p.y
        maxMove = 0; multiSeen = false; twoTap = false; pinchVel = nil; accTan = 0; accRad = 0
        let seq = !caught && t - tapT <= 0.3 && hypot(p.x - tapX, p.y - tapY) < 100 * density ? tapCount + 1 : 1
        if seq == 1 { tapCount = 0 }
        let g = geom, d = hypot(p.x - cam.ox, p.y - cam.oy) / cam.s
        downOnRing = d >= max(g.innerR, holeR * g.outerR) && d <= g.outerR
        mode = seq == 2 ? .qsPending : (seq >= 3 ? .triplePending : (downOnRing ? .undecided : .centerPending))
        cum = [0, 0, 0, 0]
        samples.removeAll(); push(t)
    }

    func touchMove(_ all: [Touch], _ t: Double) {
        if mode == .multi && all.count >= 2 { pairMove(all, t); return }
        guard let p = all.first else { return }
        let x = p.x, y = p.y
        maxMove = max(maxMove, hypot(x - downX, y - downY))
        switch mode {
        case .qsPending:
            if maxMove >= slop { mode = .qs; lastX = x; lastY = y }
            return
        case .qs: // one-finger zoom: 180 pt down = ×2
            cum[3] += zoomRubber(exp((y - lastY) * log(2) / (180 * density)), downX, downY)
            push(t)
            zoomFx = downX; zoomFy = downY; lastX = x; lastY = y
            return
        case .triplePending:
            if maxMove < slop { return }
            mode = downOnRing ? .undecided : .pan
        case .centerPending:
            if maxMove < slop { return }
            mode = .pan
        default: break
        }
        let dx = x - lastX, dy = y - lastY
        if dx == 0 && dy == 0 { return }
        let px = lastX, py = lastY
        lastX = x; lastY = y
        if mode == .undecided {
            let r = max(hypot(px - cam.ox, py - cam.oy), 1), ux = (px - cam.ox) / r, uy = (py - cam.oy) / r
            accRad += dx * ux + dy * uy
            accTan += -dx * uy + dy * ux
            let at = abs(accTan), ar = abs(accRad), lock = 10 * density
            if at >= lock && at >= ar * 1.4 { mode = .rotate } else if ar >= lock && ar >= at * 1.4 { mode = .pan } else { return }
        }
        if mode == .pan {
            panRubber(dx, dy)
            cum[1] += dx; cum[2] += dy
        } else {
            let rot = wrapPi(atan2(y - cam.oy, x - cam.ox) - atan2(py - cam.oy, px - cam.ox))
            rotateAbout(rot, cam.ox, cam.oy)
            cum[0] += rot
            rotPivotWheel = true
            rotR = max(hypot(px - cam.ox, py - cam.oy), 1)
        }
        push(t)
    }

    private func pairMove(_ all: [Touch], _ t: Double) {
        guard let q1 = all.first(where: { $0.id == p1.id }), let q2 = all.first(where: { $0.id == p2.id }) else {
            p1 = all[0]; p2 = all[1]
            return
        }
        let mx = (q1.x + q2.x) / 2, my = (q1.y + q2.y) / 2
        let sp = hypot(p2.x - p1.x, p2.y - p1.y), sq = hypot(q2.x - q1.x, q2.y - q1.y)
        if twoTap && (hypot(mx - twoX, my - twoY) > slop || abs(sq - twoSpan) > slop) { twoTap = false }
        let dx = mx - (p1.x + p2.x) / 2, dy = my - (p1.y + p2.y) / 2
        panRubber(dx, dy)
        let dTh = wrapPi(atan2(q2.y - q1.y, q2.x - q1.x) - atan2(p2.y - p1.y, p2.x - p1.x))
        var dLn = 0.0
        if sp > 1 && sq > 1 {
            pairLn += log(sq / sp)
            dLn = zoomRubber(sq / sp, mx, my)
        }
        rotPivotWheel = false; rotPx = mx; rotPy = my; rotR = max(sq / 2, 40)
        pairRot += dTh
        var applied = 0.0
        if rotUnlocked { rotateAbout(dTh, mx, my); applied = dTh } else {
            // Threshold grows with zoom: a pinch with a slight twist does not rotate.
            let thr = (motion.rotThreshold + motion.rotZoomK * abs(pairLn) / log(2)) * .pi / 180
            if abs(pairRot) > thr { rotUnlocked = true; rotBacklog += pairRot; running = true }
        }
        cum[0] += applied; cum[1] += dx; cum[2] += dy; cum[3] += dLn
        push(t)
        zoomFx = mx; zoomFy = my
        p1 = q1; p2 = q2
    }

    /// A finger was lifted; rest — those still down, (x, y) — where it left the screen.
    func touchUp(_ rest: [Touch], x: Double, y: Double, _ t: Double) {
        if rest.count >= 2 { p1 = rest[0]; p2 = rest[1]; return }
        if rest.count == 1 {
            pinchVel = velocity(t); pinchUpT = t
            lastX = rest[0].x; lastY = rest[0].y
            mode = .pan
            cum = [0, 0, 0, 0]
            samples.removeAll(); push(t)
            return
        }
        touching = false
        let isTap = !multiSeen && !caught && maxMove < slop && t - downT < 0.28
        if twoTap && t - twoT < 0.35 {
            tapCount = 0; tapT = -10
            animateZoom(-log(2), twoX, twoY)
            return
        }
        if isTap && mode == .qsPending {
            tapCount = 2; tapT = t; tapX = x; tapY = y
            animateZoom(log(2), downX, downY)
            return
        }
        if isTap && mode == .triplePending {
            tapCount = 0; tapT = -10
            animateReset()
            return
        }
        if isTap { tapCount = 1; tapT = t; tapX = x; tapY = y } else { tapCount = 0 }
        fling(t)
    }

    func touchCancel() { touching = false; stop(); running = true }

    private func fling(_ t: Double) {
        let v = pinchVel != nil && t - pinchUpT < 0.06 ? pinchVel! : velocity(t)
        vRot = v[0] * motion.launch; vPanX = v[1] * motion.launch; vPanY = v[2] * motion.launch; vZoom = v[3] * motion.launch
        if caught && t - downT < 0.3 { // a quick repeated fling adds up
            if carRot * vRot > 0 && carPivot == rotPivotWheel { vRot += carRot * motion.boost }
            if carX * vPanX + carY * vPanY > 0 { vPanX += carX * motion.boost; vPanY += carY * motion.boost }
        }
        let rs = abs(vRot) * rotR
        if rs > 30000 { vRot *= 30000 / rs }
        if rs < 40 { vRot = 0 }
        let ps = hypot(vPanX, vPanY)
        if ps > 30000 { vPanX *= 30000 / ps; vPanY *= 30000 / ps }
        if ps < 60 { vPanX = 0; vPanY = 0 }
        vZoom = clamp(vZoom, -8, 8)
        if abs(vZoom) < 0.2 { vZoom = 0 }
        running = true
    }
}
