import QuartzCore
import UIKit

struct FrameStats {
    var fps = 0.0, worstMs = 0.0, mainMs = 0.0, maxMainMs = 0.0
    var frames = 0, slow = 0, fallbackFrames = 0, holeFrames = 0
}

/// The wheel: backdrop, tiles, bodies, grain; touches go to WheelCamera.
final class WheelView: UIView {
    private var settings = WheelSettings()
    private(set) var look = Look(Design())
    private var events = EventIndex([])
    private var now = Civil.now()
    private lazy var tm = TimeMap(now: now, settings)
    private lazy var tmDyn = tm
    private(set) lazy var camera = WheelCamera(timeMap: { [unowned self] in self.tmDyn })
    private lazy var tiles = TileEngine(onReady: { [weak self] in self?.invalidate() })
    private let bodies = BodiesLayer()
    private let backdrop = CALayer(), content = CALayer(), grain = CALayer()
    private let hud = UILabel()

    private var link: CADisplayLink?
    private var second: Timer?
    private var dirty = true
    private var sceneDirty = true, dataChanged = true, dropScene = true
    private var gen = 0, flip = 0.0
    private var lastTick = 0.0
    private var pxW = 0.0, pxH = 0.0
    private var backdropKey = "", grainKey = ""
    private var touches: [UITouch] = []
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextId = 0

    var motion: MotionSettings { get { camera.motion } set { camera.motion = newValue } }
    var showsHud = false { didSet { hud.isHidden = !showsHud; invalidate() } }
    var onCameraRest: ((CameraState) -> Void)?
    /// Test hook: extra camera motion, called each frame with dt; false = finished.
    var script: ((Double) -> Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isOpaque = true
        accessibilityIdentifier = "wheel"
        isAccessibilityElement = true
        accessibilityLabel = tr("Year wheel", "Круг года")
        for l in [backdrop, content, grain] { l.anchorPoint = .zero; layer.addSublayer(l) }
        content.addSublayer(tiles.root)
        content.addSublayer(bodies.root)
        hud.numberOfLines = 0
        hud.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hud.textColor = .white
        hud.backgroundColor = UIColor(white: 0, alpha: 0.6)
        hud.isHidden = true
        hud.accessibilityIdentifier = "hud"
        addSubview(hud)

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch))
        pinch.allowedTouchTypes = []
        let rot = UIRotationGestureRecognizer(target: self, action: #selector(onRotate))
        rot.allowedTouchTypes = []
        [scroll, pinch, rot].forEach(addGestureRecognizer)
        NotificationCenter.default.addObserver(self, selector: #selector(lowMemory),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func lowMemory() { tiles.trim() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate(); link = nil
        second?.invalidate(); second = nil
        guard window != nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        second = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.timePxPerSec > 0.003 else { return }
            self.invalidate()
        }
        invalidate()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let k = Double(window?.screen.scale ?? traitCollection.displayScale)
        let nw = (Double(bounds.width) * k).rounded(), nh = (Double(bounds.height) * k).rounded()
        guard nw > 0, nh > 0, k > 0 else { return }
        camera.density = k
        if nw != pxW || nh != pxH {
            pxW = nw; pxH = nh
            tmDyn = TimeMap(now: Civil.now(), settings)
            camera.resize(nw, nh)
            dropScene = true; sceneDirty = true; dataChanged = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.setAffineTransform(CGAffineTransform(scaleX: 1 / k, y: 1 / k))
        backdrop.frame = bounds
        grain.frame = bounds
        CATransaction.commit()
        invalidate()
    }

    func invalidate() {
        dirty = true
        if let l = link, l.isPaused { lastTick = 0; l.isPaused = false }
    }

    func update(settings new: WheelSettings, events list: [CalendarEvent]) {
        let old = settings
        now = Civil.now()
        if old.nowAtBottom == new.nowAtBottom,
           old.arrowMoves != new.arrowMoves || old.counterClockwise != new.counterClockwise || old.keplerOrbit != new.keplerOrbit {
            // The hand stays where it is on screen.
            camera.cam.th += TimeMap(now: now, old).nowAngle - TimeMap(now: now, new).nowAngle
        }
        if old.design != new.design || gen == 0 { look = Look(new.design) }
        settings = new
        camera.holeR = look.holeR
        tm = TimeMap(now: now, new)
        tmDyn = tm
        let shown = list.filter { new.calendarFilter.allows($0.calendarId) }
        events = EventIndex(buildEventBands(shown, year: tm.year, nowFrac: tm.nowFrac, largeOnTop: new.largeEventsOnTop))
        sceneDirty = true; dataChanged = true
        invalidate()
    }

    var eventCount: Int { events.all.count }
    var isSettled: Bool { tiles.settled && !camera.running && !sceneDirty }

    // ── Frame ────────────────────────────────────────────────────────────────

    private var timePxPerSec: Double { pxW <= 0 ? 0 : 2 * .pi * WheelGeom(pxW, pxH).tipR * camera.cam.s / tm.totalSec }

    private func timeRot(_ t: TimeMap) -> Double {
        settings.arrowMoves ? 0 : t.dir * t.offsetOf(t.fracOf(frameNow))
    }
    private var frameNow = Civil.now()
    private var prevCam = CameraState(), vel = CameraVelocity()

    @objc private func tick(_ l: CADisplayLink) {
        let t0 = CACurrentMediaTime()
        let dt = lastTick == 0 ? 1.0 / 120 : l.timestamp - lastTick
        let continuous = lastTick != 0
        lastTick = l.timestamp
        let wasRunning = camera.running
        var active = camera.step(dt)
        if let s = script { if s(dt) { active = true } else { script = nil } }
        if wasRunning && !active && !camera.touching { onCameraRest?(camera.cam) }
        guard pxW > 0, active || dirty || wasRunning else { idle(l); return }
        dirty = false
        let more = render(dt, active: active)
        record(dt: continuous ? dt : 0, main: CACurrentMediaTime() - t0)
        if more || timePxPerSec > 0.05 { dirty = true }
        if !active && !dirty { idle(l) }
    }

    private func idle(_ l: CADisplayLink) {
        if camera.running || dirty || script != nil { return }
        l.isPaused = true
        vel = CameraVelocity()
    }

    private func render(_ dt: Double, active: Bool) -> Bool {
        frameNow = Civil.now()
        tmDyn = TimeMap(now: frameNow, settings)
        let cam = camera.cam
        if dt > 0 && dt < 0.12 {
            let k = 0.5
            vel.x += k * ((cam.ox - prevCam.ox) / dt - vel.x)
            vel.y += k * ((cam.oy - prevCam.oy) / dt - vel.y)
            vel.th += k * ((cam.th - prevCam.th) / dt - vel.th)
            vel.ls += k * (log(cam.s / prevCam.s) / dt - vel.ls)
        }
        prevCam = cam
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawBackdrop()
        let still = !active && !camera.touching
        if still && abs(wrapPi(cam.th + timeRot(tm) - flip)) > 0.15 { sceneDirty = true } // labels flip at rest
        if sceneDirty && (dataChanged || still) {
            gen += 1
            flip = cam.th + timeRot(tm)
            tiles.setScene(TileScene(gen: gen, w: pxW, h: pxH, settings: settings, look: look, tm: tm, events: events,
                                     flip: flip, density: camera.density), dropAll: dropScene)
            sceneDirty = false; dataChanged = false; dropScene = false
        }
        let more = tiles.frame(cam, vel, w: pxW, h: pxH, outerR: WheelGeom(pxW, pxH).outerR, rotOf: timeRot)
        bodies.update(cam, w: pxW, h: pxH, tm: tmDyn, settings: settings, look: look, density: camera.density)
        CATransaction.commit()
        return more
    }

    private func drawBackdrop() {
        let d = look.d, key = "\(pxW)x\(pxH)|\(d.backdrop)|\(d.stars)"
        if key != backdropKey {
            backdropKey = key
            let c = makeContext(Int(pxW), Int(pxH))
            let p = CGPoint(x: pxW / 2, y: pxH * 0.45)
            let g = CGGradient(colorsSpace: sRGB, colors: [cg(look.bd.bg0), cg(look.bd.bg1)] as CFArray, locations: [0, 1])!
            c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: max(pxW, pxH) * 0.75, options: [.drawsAfterEndLocation])
            if d.stars && look.dark {
                var rnd = SeededRandom(7)
                for (n, size, a) in [(220, 1.2, 0.35), (90, 1.9, 0.55), (28, 2.8, 0.8)] {
                    c.setFillColor(cg(withAlpha(WHITE, a)))
                    let r = size * camera.density / 2.75
                    for _ in 0..<n { c.fillEllipse(in: CGRect(x: rnd.next() * pxW - r, y: rnd.next() * pxH - r, width: 2 * r, height: 2 * r)) }
                }
            }
            backdrop.contents = c.makeImage()
        }
        let gk = d.grain <= 0 ? "" : "\(pxW)x\(pxH)|\(d.grain)|\(look.dark)"
        if gk != grainKey {
            grainKey = gk
            grain.contents = gk.isEmpty ? nil : grainImage(d.grain, dark: look.dark)
        }
    }

    /// Grain as plain black/white with alpha: same look as overlay/multiply of grey noise,
    /// without a blend mode that would force an offscreen pass each frame.
    private func grainImage(_ amount: Double, dark: Bool) -> CGImage? {
        let n = 256, a = amount * (dark ? 0.55 : 0.45)
        var rnd = SeededRandom(11)
        var px = [UInt32](repeating: 0, count: n * n)
        for i in 0..<px.count {
            let v = rnd.next()
            if !dark { px[i] = UInt32(a * (1 - v) * 255) << 24 }
            else if v < 0.5 { px[i] = UInt32(a * (1 - 2 * v) * 255) << 24 }
            else { let w = UInt32(a * (2 * v - 1) * 0.22 * 255); px[i] = w << 24 | w << 16 | w << 8 | w }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let data = px.withUnsafeBytes { Data($0) }
        guard let p = CGDataProvider(data: data as CFData),
              let tile = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: sRGB,
                                 bitmapInfo: info, provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let c = makeContext(Int(pxW), Int(pxH))
        c.interpolationQuality = .none
        c.draw(tile, in: CGRect(x: 0, y: 0, width: n, height: n), byTiling: true)
        return c.makeImage()
    }

    // ── Frame statistics (HUD, benchmark) ────────────────────────────────────

    private var log_: [(t: Double, dt: Double, main: Double, fb: Bool, hole: Bool)] = []
    func resetStats() { log_.removeAll() }
    func stats(last: Double = .infinity) -> FrameStats {
        var s = FrameStats()
        let t = CACurrentMediaTime()
        var sum = 0.0, main = 0.0
        for f in log_ where t - f.t <= last && f.dt > 0 && f.dt < 0.25 {
            s.frames += 1; sum += f.dt; main += f.main
            s.worstMs = max(s.worstMs, f.dt * 1000); s.maxMainMs = max(s.maxMainMs, f.main * 1000)
            if f.dt > 0.0205 { s.slow += 1 }
            if f.fb { s.fallbackFrames += 1 }
            if f.hole { s.holeFrames += 1 }
        }
        if s.frames > 0 { s.fps = Double(s.frames) / sum; s.mainMs = main / Double(s.frames) * 1000 }
        return s
    }
    var tileMs: Double { tiles.lastJobMs }

    private func record(dt: Double, main: Double) {
        log_.append((CACurrentMediaTime(), dt, main, tiles.fallbacks > 0, tiles.holes > 0))
        if log_.count > 6000 { log_.removeFirst(2000) }
        guard showsHud else { return }
        let s = stats(last: 2)
        hud.text = String(format: " fps %.0f \n slow >20ms: %d of %d \n worst %.0f ms \n main %.1f ms (max %.1f) \n fallback %d, holes %d \n tile %.0f ms \n tiles %d, pending %d \n zoom %.2f ",
                          s.fps, s.slow, s.frames, s.worstMs, s.mainMs, s.maxMainMs, s.fallbackFrames, s.holeFrames,
                          tiles.lastJobMs, tiles.cachedCount, tiles.pendingCount, camera.cam.s)
        let size = hud.sizeThatFits(bounds.size)
        hud.frame = CGRect(x: bounds.width - size.width - 12, y: safeAreaInsets.top + 12, width: size.width, height: size.height)
    }

    // ── Input ────────────────────────────────────────────────────────────────

    private func snapshot() -> [Touch] {
        touches.map { t in
            let p = t.location(in: self)
            return Touch(id: ids[ObjectIdentifier(t)] ?? -1, x: p.x * camera.density, y: p.y * camera.density)
        }
    }

    override func touchesBegan(_ new: Set<UITouch>, with event: UIEvent?) {
        for t in new.sorted(by: { $0.timestamp < $1.timestamp }) {
            touches.append(t)
            ids[ObjectIdentifier(t)] = nextId
            nextId += 1
            camera.touchDown(snapshot(), t.timestamp)
        }
        invalidate()
    }
    override func touchesMoved(_ moved: Set<UITouch>, with event: UIEvent?) {
        camera.touchMove(snapshot(), moved.first?.timestamp ?? CACurrentMediaTime())
        invalidate()
    }
    override func touchesEnded(_ ended: Set<UITouch>, with event: UIEvent?) {
        for t in ended {
            let p = t.location(in: self)
            touches.removeAll { $0 === t }
            ids[ObjectIdentifier(t)] = nil
            camera.touchUp(snapshot(), x: p.x * camera.density, y: p.y * camera.density, t.timestamp)
        }
        invalidate()
    }
    override func touchesCancelled(_ cancelled: Set<UITouch>, with event: UIEvent?) {
        touches.removeAll { cancelled.contains($0) }
        cancelled.forEach { ids[ObjectIdentifier($0)] = nil }
        if touches.isEmpty { camera.touchCancel() } else { camera.touchDown(snapshot(), CACurrentMediaTime()) }
        invalidate()
    }

    @objc private func onScroll(_ r: UIPanGestureRecognizer) {
        let d = r.translation(in: self), p = r.location(in: self), k = camera.density
        r.setTranslation(.zero, in: self)
        if r.modifierFlags.contains(.command) || d.x == 0 && abs(d.y) >= 8 && r.numberOfTouches == 0 && r.state == .changed && r.velocity(in: self) == .zero {
            camera.wheelZoom(exp(d.y / 180), p.x * k, p.y * k)
        } else {
            camera.trackpadPan(d.x * k, d.y * k)
        }
        invalidate()
    }
    @objc private func onPinch(_ r: UIPinchGestureRecognizer) {
        let p = r.location(in: self), k = camera.density
        if r.scale > 0 { camera.wheelZoom(r.scale, p.x * k, p.y * k) }
        r.scale = 1
        invalidate()
    }
    @objc private func onRotate(_ r: UIRotationGestureRecognizer) {
        let p = r.location(in: self), k = camera.density
        camera.trackpadRotate(r.rotation, p.x * k, p.y * k)
        r.rotation = 0
        invalidate()
    }
}

struct SeededRandom {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> Double {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Double(s >> 11) / Double(1 << 53)
    }
}
