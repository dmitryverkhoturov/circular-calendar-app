import Foundation

// The "made-up user": fills the wheel for ±6 months around any date
// (demo mode, screenshots, no calendar access). Same data as on Android.

func buildMockEvents(now: LocalSec = Civil.now()) -> [CalendarEvent] {
    let blue: UInt32 = 0xFF4A90D9, green: UInt32 = 0xFF27AE60, orange: UInt32 = 0xFFE67E22
    let purple: UInt32 = 0xFF8E44AD, teal: UInt32 = 0xFF16A085, red: UInt32 = 0xFFE74C3C
    let today = Civil.startOfDay(now)
    let year = Civil.year(now)
    var out: [CalendarEvent] = []

    func on(_ m: Int, _ d: Int) -> LocalSec {
        (-1...1).map { Civil.at(year + $0, m, d) }.min { abs($0 - today) < abs($1 - today) }!
    }
    func ev(_ en: String, _ ru: String, _ m1: Int, _ d1: Int, _ m2: Int, _ d2: Int, _ c: UInt32, _ cal: String) {
        let s = on(m1, d1), y = Civil.year(s)
        var e = Civil.at(y, m2, d2) + Civil.day
        if e < s { e = Civil.at(y + 1, m2, d2) + Civil.day }
        out.append(CalendarEvent(id: "m\(out.count)", title: tr(en, ru), start: s, end: e, color: c, calendarId: cal))
    }
    func day(_ en: String, _ ru: String, _ m: Int, _ d: Int, _ c: UInt32, _ cal: String) {
        ev(en, ru, m, d, m, d, c, cal)
    }

    ev("Trip to Rome", "Поездка в Рим", 4, 24, 4, 29, orange, "travel")
    ev("Guitar lessons", "Уроки гитары", 5, 4, 6, 29, teal, "hobby")
    day("Mom's birthday", "День рождения мамы", 5, 17, purple, "family")
    ev("Moving to a new flat", "Переезд", 6, 5, 6, 8, red, "home")
    day("Anna & Tom's wedding", "Свадьба Ани и Тома", 6, 20, purple, "family")
    ev("Seaside vacation", "Отпуск на море", 7, 10, 7, 24, orange, "travel")
    ev("Camping", "Поход", 8, 14, 8, 17, green, "sport")
    ev("Music festival", "Музыкальный фестиваль", 8, 28, 8, 31, purple, "family")
    ev("Marathon training", "Подготовка к марафону", 9, 1, 10, 25, green, "sport")
    ev("Conference in Berlin", "Конференция в Берлине", 9, 15, 9, 18, blue, "work")
    ev("Grandparents visiting", "Бабушка и дедушка в гостях", 10, 20, 10, 24, purple, "family")
    day("City marathon", "Городской марафон", 10, 26, green, "sport")
    day("Friend's birthday", "День рождения друга", 11, 8, purple, "family")
    ev("Trip to Lisbon", "Поездка в Лиссабон", 11, 12, 11, 16, orange, "travel")
    day("Project presentation", "Презентация проекта", 11, 25, blue, "work")
    ev("Christmas with family", "Рождество с семьёй", 12, 24, 12, 26, red, "home")
    ev("New Year in the mountains", "Новый год в горах", 12, 29, 1, 4, orange, "travel")
    ev("Yoga retreat", "Йога-ретрит", 1, 16, 1, 19, green, "sport")
    ev("Pottery class", "Курс керамики", 2, 2, 3, 30, teal, "hobby")
    day("My birthday", "Мой день рождения", 2, 21, purple, "family")
    ev("Trip to Japan", "Поездка в Японию", 3, 20, 4, 2, orange, "travel")
    ev("Weekend in Prague", "Выходные в Праге", 10, 2, 10, 4, orange, "travel")
    ev("Book fair", "Книжная ярмарка", 10, 9, 10, 11, teal, "hobby")
    day("Halloween party", "Вечеринка на Хэллоуин", 10, 31, purple, "family")
    ev("Painting the kitchen", "Красим кухню", 11, 20, 11, 22, red, "home")
    day("Parents' anniversary", "Годовщина родителей", 12, 5, purple, "family")
    ev("Ice skating season", "Сезон катка", 12, 1, 2, 28, green, "sport")
    ev("Ski trip", "Поездка на лыжах", 2, 12, 2, 16, orange, "travel")
    ev("Spring cleaning", "Весенняя уборка", 3, 7, 3, 8, red, "home")
    ev("Garden season", "Сезон на даче", 5, 1, 9, 30, green, "home")
    ev("Kids' summer camp", "Летний лагерь детей", 7, 27, 8, 7, purple, "family")
    day("Dad's birthday", "День рождения папы", 9, 6, purple, "family")
    ev("Language course", "Курс испанского", 9, 7, 12, 18, teal, "hobby")

    func e(_ d: Int, _ h: Int, _ m: Int, _ mins: Int, _ en: String, _ ru: String, _ c: UInt32, _ cal: String) {
        let s = today + Double(d) * Civil.day + Double(h * 3600 + m * 60)
        out.append(CalendarEvent(id: "s\(out.count)", title: tr(en, ru), start: s, end: s + Double(mins * 60), color: c, calendarId: cal))
    }
    e(-9, 10, 0, 240, "Lunch with Max", "Обед с Максом", purple, "family")
    e(-8, 17, 0, 240, "Swimming", "Бассейн", green, "sport")
    e(-7, 9, 0, 240, "Groceries", "Продукты", red, "home")
    e(-6, 18, 0, 270, "Theatre", "Театр", purple, "family")
    e(-5, 10, 0, 300, "Museum", "Музей", teal, "hobby")
    e(-4, 17, 0, 240, "Gym", "Спортзал", green, "sport")
    e(-3, 11, 0, 240, "Flea market", "Блошиный рынок", red, "home")
    e(-2, 7, 0, 150, "Yoga", "Йога", green, "sport")
    e(-2, 11, 0, 210, "Book club", "Книжный клуб", teal, "hobby")
    e(-1, 9, 0, 180, "Coffee with Kate", "Кофе с Катей", purple, "family")
    e(-1, 14, 0, 240, "Lunch with Ann", "Обед с Аней", purple, "family")
    e(0, 9, 0, 210, "Piano lesson", "Урок фортепиано", teal, "hobby")
    e(0, 14, 0, 210, "Lunch with Max", "Обед с Максом", purple, "family")
    e(0, 18, 30, 270, "Dinner with friends", "Ужин с друзьями", purple, "family")
    e(1, 8, 30, 210, "Dentist", "Стоматолог", red, "home")
    e(1, 13, 0, 240, "Bike ride", "Велопрогулка", green, "sport")
    e(1, 18, 30, 270, "Movie night", "Кино вечером", purple, "family")
    e(2, 9, 0, 210, "Farmers market", "Фермерский рынок", red, "home")
    e(2, 13, 30, 240, "Brunch with Sara", "Бранч с Сашей", purple, "family")
    e(2, 18, 30, 270, "Board games", "Настолки", teal, "hobby")
    e(3, 9, 0, 180, "Car service", "Сервис машины", red, "home")
    e(3, 15, 0, 240, "Kids' football", "Футбол у детей", purple, "family")
    e(4, 9, 0, 240, "Doctor", "Врач", red, "home")
    e(4, 18, 0, 270, "Concert", "Концерт", purple, "family")
    e(5, 10, 0, 300, "Pottery", "Керамика", teal, "hobby")
    e(6, 11, 0, 300, "Picnic", "Пикник", purple, "family")
    e(7, 17, 0, 240, "Swimming", "Бассейн", green, "sport")
    e(8, 9, 0, 240, "Job interview", "Собеседование", blue, "work")
    e(9, 15, 0, 240, "Parents' evening", "Родительское собрание", purple, "family")
    e(10, 9, 0, 480, "Hike", "Поход в горы", orange, "travel")

    let t0 = Civil.dayIndex(today)
    for d in -183...183 where abs(d) > 10 {
        switch Civil.weekday(t0 + d) {
        case 1, 3: e(d, 17, 0, 240, "Gym", "Спортзал", green, "sport")
        case 2: e(d, 18, 0, 240, "Spanish", "Испанский", teal, "hobby")
        case 5: e(d, 10, 0, 300, "Guitar", "Гитара", teal, "hobby")
        case 6: e(d, 12, 0, 360, "Family lunch", "Обед с семьёй", purple, "family")
        default: break
        }
    }
    return out
}

/// Heavy calendar, ~2000 instances like on a real phone.
func buildStressEvents(now: LocalSec = Civil.now()) -> [CalendarEvent] {
    let cols: [UInt32] = [0xFF4A90D9, 0xFF27AE60, 0xFFE67E22, 0xFF8E44AD, 0xFF16A085, 0xFFE74C3C]
    var out = buildMockEvents(now: now)
    var seed: UInt64 = 5
    func rnd(_ n: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(n))
    }
    let t0 = Civil.startOfDay(now)
    for d in -183...183 {
        let base = t0 + Double(d) * Civil.day
        for n in 0..<(3 + rnd(4)) {
            let s = base + Double(9 + rnd(9)) * 3600
            out.append(CalendarEvent(id: "x\(d).\(n)", title: tr("Team call", "Созвон с командой"), start: s,
                                     end: s + Double(1 + rnd(3)) * 1800, color: cols[rnd(6)], calendarId: "work"))
        }
    }
    return out
}
