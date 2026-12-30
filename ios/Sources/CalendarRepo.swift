import EventKit

/// Reads the system calendars (iCloud, Google and others added in iPadOS settings).
final class CalendarRepo {
    let store = EKEventStore()

    var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        if allowed { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Everything within a year around now; call off the main thread.
    func load() -> ([CalendarInfo], [CalendarEvent]) {
        let cals = store.calendars(for: .event)
        let infos = cals.map { CalendarInfo(id: $0.calendarIdentifier, name: $0.title, color: argb($0.cgColor), account: $0.source?.title ?? "") }
        let year = 366 * 86400.0
        let p = store.predicateForEvents(withStart: Date(timeIntervalSinceNow: -year), end: Date(timeIntervalSinceNow: year), calendars: nil)
        var out: [CalendarEvent] = []
        for e in store.events(matching: p) {
            guard let s = e.startDate, let en = e.endDate, let cal = e.calendar else { continue }
            var a = Civil.local(s), b = Civil.local(en)
            if e.isAllDay {
                a = Civil.startOfDay(a)
                b = max(a, Civil.startOfDay(b - 1)) + Civil.day
            }
            out.append(CalendarEvent(id: "\(e.calendarItemIdentifier)#\(out.count)", title: e.title ?? tr("(untitled)", "(без названия)"),
                                     start: a, end: b, color: argb(cal.cgColor), calendarId: cal.calendarIdentifier, allDay: e.isAllDay))
        }
        return (infos.sorted { ($0.account, $0.name) < ($1.account, $1.name) }, out)
    }
}
