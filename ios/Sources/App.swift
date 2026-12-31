import EventKit
import SwiftUI

@main
struct CircularCalendarApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainScreen(model: model)
                .onChange(of: phase) { _, p in
                    if p == .active { model.refresh() } else { model.save() }
                }
        }
    }
}

/// Launch arguments for tests and screenshots, e.g. `-dbgDemo YES -dbgZoom 6` (same idea as the Android intent hooks).
enum Debug {
    static let d = UserDefaults.standard
    static func number(_ k: String) -> Double? { d.object(forKey: k) == nil ? nil : d.double(forKey: k) }
    static var demo: Bool { d.bool(forKey: "dbgDemo") }
    static var stress: Bool { d.bool(forKey: "dbgStress") }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: WheelSettings { didSet { if settings != oldValue { apply() } } }
    @Published var motion: MotionSettings { didSet { wheel.motion = motion; store("motion", motion) } }
    @Published var hud: Bool { didSet { wheel.showsHud = hud; UserDefaults.standard.set(hud, forKey: "hud") } }
    @Published var calendars: [CalendarInfo] = []
    @Published var denied = false
    @Published var showSettings = false
    @Published var benchResult = ""

    let wheel = WheelView()
    private let repo = CalendarRepo()
    private var events: [CalendarEvent] = []
    private var minute: Timer?
    private var started = false

    init() {
        settings = Self.fetch("settings") ?? WheelSettings()
        motion = Self.fetch("motion") ?? MotionSettings()
        hud = UserDefaults.standard.bool(forKey: "hud") || Debug.d.bool(forKey: "dbgHud")
        if let i = Debug.number("dbgPreset") { settings.design = PRESETS[clamp(Int(i), 0, PRESETS.count - 1)].design }
        if Debug.d.object(forKey: "dbgOrbits") != nil { settings.showOrbits = Debug.d.bool(forKey: "dbgOrbits") }
        events = Debug.stress ? buildStressEvents() : buildMockEvents()
        wheel.motion = motion
        wheel.showsHud = hud
        if !Debug.demo && !Debug.stress, let c: [Double] = Self.fetch("camera"), c.count == 4 {
            pendingCamera = CameraState(s: c[0], th: c[1], ox: c[2], oy: c[3])
        }
        wheel.update(settings: settings, events: events)
        minute = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.push() }
        }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: repo.store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Saved camera: zoom, rotation and the wheel centre relative to the screen centre, in units of the short side.
    private var pendingCamera: CameraState?

    func wheelDidLayout() {
        guard !started, wheel.camera.w > 0 else { return }
        started = true
        let c = wheel.camera
        if let p = pendingCamera {
            let m = min(c.w, c.h)
            c.cam = CameraState(s: p.s, th: p.th, ox: c.w / 2 + p.ox * m, oy: c.h / 2 + p.oy * m)
            c.snapIntoBounds()
        }
        if let z = Debug.number("dbgZoom") {
            var secs = Debug.number("dbgSecs") ?? 0
            if let n = Debug.number("dbgNoon") { // noon of day n from today, whatever the clock says
                let now = Civil.now()
                secs = Civil.startOfDay(now) + (n + 0.5) * Civil.day - now
            }
            var rf = Debug.number("dbgRf") ?? 1
            if let row = Debug.number("dbgRow") { // label row: 1 day, 2 hours, 3 minutes, 4 seconds
                let year = TimeMap(now: Civil.now(), settings).totalSec
                rf = timeLabelRows(c.geom.outerR, year, wheel.look.face.digitH)[clamp(Int(row), 1, 4) - 1] / c.geom.outerR
            }
            c.look(zoom: z, secs: secs, rf: rf, th: Debug.number("dbgTh") ?? 0)
            if let x = Debug.number("dbgCx") { c.cam.ox = c.w * x }
            if let y = Debug.number("dbgCy") { c.cam.oy = c.h * y }
        }
        wheel.invalidate()
        if Debug.d.bool(forKey: "dbgSettings") { showSettings = true }
        if Debug.d.bool(forKey: "dbgBench") { runBench() }
        if !Debug.demo && !Debug.stress { Task { if await repo.requestAccess() { refresh() } else { denied = true } } }
    }

    private static func fetch<T: Decodable>(_ k: String) -> T? {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func store<T: Encodable>(_ k: String, _ v: T) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: k) }

    private func apply() {
        if !Debug.demo && !Debug.stress { store("settings", settings) }
        push()
    }
    private func push() { wheel.update(settings: settings, events: events) }

    func save() {
        let c = wheel.camera
        guard started, c.w > 0, !Debug.demo, !Debug.stress else { return }
        let m = min(c.w, c.h)
        store("camera", [c.cam.s, c.cam.th, (c.cam.ox - c.w / 2) / m, (c.cam.oy - c.h / 2) / m])
    }

    func refresh() {
        if Debug.demo || Debug.stress { return }
        guard repo.allowed else { push(); return }
        let repo = repo
        Task.detached(priority: .userInitiated) {
            let (cals, evs) = repo.load()
            await MainActor.run {
                self.denied = false
                self.calendars = cals
                if !cals.isEmpty {
                    self.events = evs
                    if let ids = self.settings.calendarFilter.allowedIds, !ids.isEmpty, ids.isDisjoint(with: cals.map(\.id)) {
                        self.settings.calendarFilter = CalendarFilter()
                    }
                }
                self.push()
            }
        }
    }

    // ── Benchmark: the same scripted ride on every device ────────────────────

    func runBench() {
        showSettings = false
        benchResult = ""
        let w = wheel, c = w.camera
        let phases: [(name: String, zoom: Double, rf: Double)] = [("year", 1, 0), ("month", 7, 0.85), ("days", 25, 0.95), ("hours", 400, 0.97)]
        let total = Double(phases.count) * 4 + 6
        var t = 0.0, phase = -1
        var report: [String] = []
        func note(_ name: String) {
            let s = w.stats()
            report.append(String(format: "%@ fps=%.1f slow=%d/%d worst=%.1f main=%.2f mainMax=%.1f fallback=%d holes=%d tile=%.1f",
                                 name, s.fps, s.slow, s.frames, s.worstMs, s.mainMs, s.maxMainMs, s.fallbackFrames, s.holeFrames, w.tileMs))
            w.resetStats()
        }
        var warm = 0.0
        w.script = { [weak self] dt in
            if phase < 0 && !w.isSettled && warm < 5 { warm += dt; return true } // the ride starts from a finished picture
            t += dt
            let p = Int(t / 4)
            if p < phases.count {
                if p != phase {
                    if phase >= 0 { note(phases[phase].name) }
                    phase = p
                    c.look(zoom: phases[p].zoom, secs: 0, rf: phases[p].rf, th: 0)
                    w.resetStats()
                }
                // Constant screen speed ≈ 1.2 screens per second along the wheel.
                c.rotateAbout(1.2 * c.w / (c.geom.outerR * max(c.cam.s, 1)) * dt, c.cam.ox, c.cam.oy)
            } else if t < total {
                if phase != phases.count {
                    note(phases[phase].name)
                    phase = phases.count
                    c.look(zoom: 1, secs: 0, rf: 0.95, th: 0)
                }
                let half = t - Double(phases.count) * 4 < 3
                c.zoomAbout(exp((half ? 1.0 : -1.0) * log(1000) / 3 * dt), c.w / 2, c.h / 2)
            } else {
                note("zoom")
                let text = report.joined(separator: "\n")
                self?.benchResult = text
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bench.txt")
                try? text.write(to: url, atomically: true, encoding: .utf8)
                c.animateReset()
                return false
            }
            return true
        }
        w.resetStats()
        w.invalidate()
    }
}

/// The wheel and the settings button. The button is a UIKit sibling of the wheel, so its touches never go to the wheel.
private struct WheelHost: UIViewRepresentable {
    let model: AppModel
    let dark: Bool, open: Bool

    final class Container: UIView {
        weak var model: AppModel?
        let gear = UIButton(type: .system)

        func setUp(_ m: AppModel) {
            model = m
            addSubview(m.wheel)
            gear.setImage(UIImage(systemName: "gearshape", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18)), for: .normal)
            gear.accessibilityIdentifier = "settings"
            gear.accessibilityLabel = tr("Settings", "Настройки")
            gear.addAction(UIAction { [weak self] _ in self?.model?.showSettings = true }, for: .primaryActionTriggered)
            addSubview(gear)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            model?.wheel.frame = bounds
            model?.wheel.layoutIfNeeded()
            gear.frame = CGRect(x: window.map { max(8, $0.safeAreaInsets.left) } ?? 8, y: window?.safeAreaInsets.top ?? 0, width: 44, height: 44)
            model?.wheelDidLayout()
        }
    }
    func makeUIView(context: Context) -> Container {
        let v = Container()
        v.setUp(model)
        return v
    }
    func updateUIView(_ v: Container, context: Context) {
        v.gear.tintColor = dark ? .white : .black
        v.gear.alpha = open ? 0.75 : 0.35
    }
}

struct MainScreen: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let dark = BACKDROPS[model.settings.design.backdrop].dark
        ZStack(alignment: .topLeading) {
            WheelHost(model: model, dark: dark, open: model.showSettings).ignoresSafeArea()
            // Popover anchor under the gear; the key shortcut lives here too.
            Button("") { model.showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
                .frame(width: 44, height: 44)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .popover(isPresented: $model.showSettings, arrowEdge: .top) {
                    SettingsPanel(model: model).frame(minWidth: 380, idealWidth: 400, minHeight: 500, idealHeight: 760)
                }
                .padding(.leading, 8)
            if !model.benchResult.isEmpty {
                Text(model.benchResult).font(.system(size: 13, design: .monospaced)).padding().background(.regularMaterial)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .accessibilityIdentifier("bench")
                    .onTapGesture { model.benchResult = "" }
            }
        }
        .preferredColorScheme(dark ? .dark : .light)
    }
}
