import Foundation

/// Naive local time: seconds since 1970-01-01 00:00 "as on the wall clock", no time zone.
/// Same idea as LocalDateTime in the Android app: the wheel is drawn in wall-clock time.
typealias LocalSec = Double

enum Civil {
    static let day = 86400.0

    /// Days since 1970-01-01 (proleptic Gregorian).
    static func days(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func ymd(_ z0: Int) -> (y: Int, m: Int, d: Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> LocalSec {
        Double(days(y, m, d)) * day + Double(h * 3600 + min * 60)
    }

    static func dayIndex(_ t: LocalSec) -> Int { Int((t / day).rounded(.down)) }
    static func startOfDay(_ t: LocalSec) -> LocalSec { Double(dayIndex(t)) * day }
    static func year(_ t: LocalSec) -> Int { ymd(dayIndex(t)).y }

    /// 0 = Monday … 6 = Sunday.
    static func weekday(_ dayIdx: Int) -> Int { floorMod(dayIdx + 3, 7) }

    static func local(_ date: Date, _ tz: TimeZone = .current) -> LocalSec {
        date.timeIntervalSince1970 + Double(tz.secondsFromGMT(for: date))
    }

    static func now() -> LocalSec { local(Date()) }

    /// Wall clock → real UTC seconds.
    static func utc(_ t: LocalSec, _ tz: TimeZone = .current) -> Double {
        var u = t
        for _ in 0..<2 { u = t - Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: u))) }
        return u
    }
}

func floorMod(_ a: Int, _ b: Int) -> Int {
    let r = a % b
    return r < 0 ? r + b : r
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { v < lo ? lo : (v > hi ? hi : v) }

/// Angle in [-π, π].
func wrapPi(_ a: Double) -> Double { remainder(a, 2 * .pi) }

let isRussian: Bool = (Locale.preferredLanguages.first ?? "en").hasPrefix("ru")
func tr(_ en: String, _ ru: String) -> String { isRussian ? ru : en }
