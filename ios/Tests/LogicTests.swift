import XCTest
@testable import CircularCalendar

final class LogicTests: XCTestCase {
    private let settings = WheelSettings()

    func testCivilDatesMatchFoundation() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        for i in stride(from: -40000, to: 60000, by: 37) {
            let c = cal.dateComponents([.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: Double(i) * 86400))
            let d = Civil.ymd(i)
            XCTAssertEqual([d.y, d.m, d.d], [c.year!, c.month!, c.day!])
            XCTAssertEqual(Civil.days(d.y, d.m, d.d), i)
            XCTAssertEqual(Civil.weekday(i), (c.weekday! + 5) % 7)
        }
    }

    func testNowIsOnTopAndTimeRunsClockwise() {
        let tm = TimeMap(now: Civil.at(2026, 6, 15, 12), settings)
        XCTAssertEqual(tm.nowAngle, -.pi / 2, accuracy: 1e-12)
        XCTAssertGreaterThan(tm.angleOf(tm.nowFrac + 0.01), tm.nowAngle) // y points down: growing angle = clockwise
        var ccw = settings; ccw.counterClockwise = true; ccw.nowAtBottom = true
        let t2 = TimeMap(now: Civil.at(2026, 6, 15, 12), ccw)
        XCTAssertEqual(t2.nowAngle, .pi / 2, accuracy: 1e-12)
        XCTAssertLessThan(t2.angleOf(t2.nowFrac + 0.01), t2.nowAngle)
    }

    func testAngleRoundTripIncludingKepler() {
        for kepler in [false, true] {
            for month in 1...12 {
                let tm = TimeMap(now: Civil.at(2026, month, 3, 5), counterClockwise: false, nowAtBottom: false, kepler: kepler)
                for i in -10...10 {
                    let f = tm.nowFrac + Double(i) * 0.049
                    XCTAssertEqual(tm.fracOfAngle(tm.angleOf(f)), f, accuracy: 1e-9)
                }
                XCTAssertEqual(abs(tm.angleOf(1) - tm.angleOf(0)), 2 * .pi, accuracy: 1e-9)
            }
        }
    }

    func testEarthPerihelionAndSeasons() {
        let days = (0..<365).map { d in (d, Astro.earth.at(Astro.jd(Civil.at(2026, 1, 1) + Double(d) * 86400)).r) }
        let peri = days.min { $0.1 < $1.1 }!.0, ap = days.max { $0.1 < $1.1 }!.0
        XCTAssertLessThan(peri, 8)
        XCTAssertTrue((180...192).contains(ap))
        for (a, b) in zip(Astro.others, [0.39, 0.72, 1.52, 5.2, 9.5, 19.2, 30.1]) {
            XCTAssertEqual(a.at(Astro.jd(Civil.at(2026, 5, 1))).r, b, accuracy: b * 0.25)
        }
    }

    func testEventsNeverOverlapWithinLayerAndLane() {
        for onTop in [false, true] {
            for month in [1, 6, 12] {
                let now = Civil.at(2026, month, month == 12 ? 31 : 1, 12)
                let tm = TimeMap(now: now, settings)
                let bands = buildEventBands(buildStressEvents(now: now), year: 2026, nowFrac: tm.nowFrac, largeOnTop: onTop)
                XCTAssertGreaterThan(bands.count, 1500)
                let rows = Dictionary(grouping: bands.filter { $0.endFrac - $0.startFrac < LARGE_BAND_FRAC }) { $0.layer * 1000 + $0.lane }
                for r in rows.values {
                    let s = r.sorted { $0.startFrac < $1.startFrac }
                    for (a, b) in zip(s, s.dropFirst()) { XCTAssertLessThanOrEqual(a.endFrac, b.startFrac + 1e-9) }
                }
            }
        }
    }

    /// On 1 January the last half-year must still be on the wheel.
    func testWheelIsFullAroundNewYear() {
        for now in [Civil.at(2026, 12, 31, 23), Civil.at(2027, 1, 1, 1)] {
            let tm = TimeMap(now: now, settings)
            let bands = buildEventBands(buildMockEvents(now: now), year: tm.year, nowFrac: tm.nowFrac, largeOnTop: true)
            let past = bands.filter { $0.endFrac < tm.nowFrac }.count, future = bands.filter { $0.startFrac > tm.nowFrac }.count
            XCTAssertGreaterThan(past, 80)
            XCTAssertGreaterThan(future, 80)
        }
    }

    func testCalendarFilter() {
        let all: Set<String> = ["a", "b"]
        var f = CalendarFilter()
        XCTAssertTrue(f.allows("a"))
        f = f.toggled("a", all: all)
        XCTAssertFalse(f.allows("a")); XCTAssertTrue(f.allows("b"))
        f = f.toggled("b", all: all)
        XCTAssertFalse(f.allows("b"))
        f = f.toggled("a", all: all).toggled("b", all: all)
        XCTAssertNil(f.allowedIds)
    }

    func testSettingsSurviveCoding() throws {
        var s = WheelSettings()
        s.design = PRESETS[3].design; s.keplerOrbit = true; s.calendarFilter.allowedIds = ["x"]
        XCTAssertEqual(try JSONDecoder().decode(WheelSettings.self, from: JSONEncoder().encode(s)), s)
    }

    func testBundledFontsLoad() {
        for (i, name) in [(7, "Nunito"), (8, "Comfortaa"), (9, "Rubik"), (10, "Unbounded")] {
            XCTAssertTrue((CTFontCopyFamilyName(Faces.of(i).font) as String).contains(name), name)
            XCTAssertGreaterThan(Faces.of(i).digitH, 0.5)
        }
    }
}
