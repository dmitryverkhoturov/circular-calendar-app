import Foundation

struct CalendarEvent {
    let id: String
    let title: String
    let start: LocalSec
    let end: LocalSec
    let color: UInt32
    var calendarId = ""
    var allDay = false
}

struct CalendarInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let color: UInt32
    var account = ""
}

/// nil = show everything; otherwise a whitelist of ids.
struct CalendarFilter: Codable, Equatable {
    var allowedIds: Set<String>?

    func allows(_ id: String) -> Bool { allowedIds?.contains(id) ?? true }

    func toggled(_ id: String, all: Set<String>) -> CalendarFilter {
        guard let cur = allowedIds else { return CalendarFilter(allowedIds: all.subtracting([id])) }
        var next = cur
        if next.remove(id) == nil { next.insert(id) }
        return next.isSuperset(of: all) ? CalendarFilter() : CalendarFilter(allowedIds: next)
    }
}

struct WheelSettings: Codable, Equatable {
    var counterClockwise = false
    var nowAtBottom = false
    var design = Design()
    var calendarFilter = CalendarFilter()
    var largeEventsOnTop = true
    var keplerOrbit = false
    var showOrbits = false
    var arrowMoves = false
}

struct MotionSettings: Codable, Equatable {
    var friction = 7.0
    var launch = 1.0
    var spring = 22.0
    var damping = 0.8
    var boost = 0.8
    var rotThreshold = 8.0
    var rotZoomK = 25.0
    var rotCatchUp = 14.0
}

final class EventBand {
    let event: CalendarEvent
    let startFrac: Double
    let endFrac: Double
    var layer = 0
    var lane = 0
    var lanes = 1

    private var cachedTitle: TitleLayout?
    private static let lock = NSLock()
    /// Written by several tile threads, hence the lock.
    var title: TitleLayout? {
        get { Self.lock.lock(); defer { Self.lock.unlock() }; return cachedTitle }
        set { Self.lock.lock(); cachedTitle = newValue; Self.lock.unlock() }
    }

    init(_ e: CalendarEvent, _ s: Double, _ en: Double) { event = e; startFrac = s; endFrac = en }
}

/// A "large" event takes at least a day on the wheel.
let LARGE_BAND_FRAC = 1.0 / 366.0

/// Bands for the ±6 months window around now. Unlike Android 0.17, the previous year is
/// covered too, so in January the last half-year does not vanish.
func buildEventBands(_ events: [CalendarEvent], year: Int, nowFrac: Double, largeOnTop: Bool) -> [EventBand] {
    var starts: [Int: Double] = [:]
    for y in (year - 3)...(year + 4) { starts[y] = Civil.at(y, 1, 1) }
    func frac(_ t: LocalSec) -> Double {
        let y = clamp(Civil.year(t), year - 3, year + 3)
        let a = starts[y]!, b = starts[y + 1]!
        return Double(y - year) + (t - a) / (b - a)
    }

    var bands: [EventBand] = []
    for e in events {
        var s = frac(e.start), en = frac(e.end)
        if en <= nowFrac - 0.5 || s >= nowFrac + 0.5 { continue }
        if en - s > 1 { s = max(s, nowFrac - 0.5); en = min(en, nowFrac + 0.5) }
        if en - s > 1e-9 { bands.append(EventBand(e, s, en)) }
    }

    // Short overlapping events share one row, split into lanes by radius.
    var units = bands.filter { $0.endFrac - $0.startFrac >= LARGE_BAND_FRAC }
    let small = bands.filter { $0.endFrac - $0.startFrac < LARGE_BAND_FRAC }.sorted { $0.startFrac < $1.startFrac }
    var groups: [(proxy: EventBand, list: [EventBand])] = []
    var i = 0
    while i < small.count {
        var j = i + 1
        var end = small[i].endFrac
        while j < small.count && small[j].startFrac < end - 1e-12 {
            end = max(end, small[j].endFrac)
            j += 1
        }
        if j - i == 1 {
            units.append(small[i])
        } else {
            let cluster = Array(small[i..<j])
            var laneEnds: [Double] = []
            for b in cluster {
                if let l = laneEnds.firstIndex(where: { $0 <= b.startFrac + 1e-12 }) {
                    laneEnds[l] = b.endFrac; b.lane = l
                } else {
                    laneEnds.append(b.endFrac); b.lane = laneEnds.count - 1
                }
            }
            for b in cluster { b.lanes = laneEnds.count }
            let proxy = EventBand(cluster[0].event, cluster[0].startFrac, end)
            groups.append((proxy, cluster))
            units.append(proxy)
        }
        i = j
    }
    if largeOnTop { assignLayersByDuration(units) } else { assignLayers(units) }
    for g in groups { for b in g.list { b.layer = g.proxy.layer } }
    return bands
}

private func assignLayers(_ bands: [EventBand]) {
    let sorted = bands.sorted { $0.startFrac != $1.startFrac ? $0.startFrac < $1.startFrac : $0.endFrac > $1.endFrac }
    var ends: [Double] = []
    for b in sorted {
        if let l = ends.firstIndex(where: { b.startFrac >= $0 - 1e-12 }) {
            ends[l] = b.endFrac; b.layer = l
        } else {
            ends.append(b.endFrac); b.layer = ends.count - 1
        }
    }
}

private func assignLayersByDuration(_ bands: [EventBand]) {
    let sorted = bands.sorted {
        let a = $0.endFrac - $0.startFrac, b = $1.endFrac - $1.startFrac
        return a != b ? a < b : $0.startFrac < $1.startFrac
    }
    var rows: [[(s: Double, e: Double)]] = []
    for b in sorted {
        var layer = 0
        while true {
            if layer == rows.count { rows.append([(b.startFrac, b.endFrac)]); break }
            let row = rows[layer]
            var lo = 0, hi = row.count
            while lo < hi { let m = (lo + hi) / 2; if row[m].s < b.startFrac { lo = m + 1 } else { hi = m } }
            let freeL = lo == 0 || row[lo - 1].e <= b.startFrac + 1e-12
            let freeR = lo == row.count || row[lo].s >= b.endFrac - 1e-12
            if freeL && freeR { rows[layer].insert((b.startFrac, b.endFrac), at: lo); break }
            layer += 1
        }
        b.layer = layer
    }
}

/// Events by time: short ones are found by binary search, long ones (few) are all checked.
final class EventIndex {
    static let shortMax = 0.01
    let all: [EventBand]
    private let short: [EventBand]
    private let long: [EventBand]

    init(_ bands: [EventBand]) {
        all = bands
        short = bands.filter { $0.endFrac - $0.startFrac <= Self.shortMax }.sorted { $0.startFrac < $1.startFrac }
        long = bands.filter { $0.endFrac - $0.startFrac > Self.shortMax }
    }

    func forVisible(full: Bool, _ fLo: Double, _ fHi: Double, _ f: (EventBand) -> Void) {
        if full || fHi - fLo > 0.9 { all.forEach(f); return }
        long.forEach(f)
        for k in -2...2 {
            let from = fLo + Double(k) - Self.shortMax, to = fHi + Double(k)
            var lo = 0, hi = short.count
            while lo < hi { let m = (lo + hi) / 2; if short[m].startFrac < from { lo = m + 1 } else { hi = m } }
            while lo < short.count && short[lo].startFrac < to { f(short[lo]); lo += 1 }
        }
    }
}
