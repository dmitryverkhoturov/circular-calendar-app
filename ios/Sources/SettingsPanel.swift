import SwiftUI

/// Native settings form in a popover.
struct SettingsPanel: View {
    @ObservedObject var model: AppModel

    private func design<T>(_ k: WritableKeyPath<Design, T>) -> Binding<T> {
        Binding(get: { model.settings.design[keyPath: k] }, set: {
            var d = model.settings.design
            d[keyPath: k] = $0
            d.preset = "custom"
            model.settings.design = d
        })
    }
    private var accent: Binding<Color> {
        Binding(get: { Color(cgColor: cg(model.settings.design.accent)) },
                set: { design(\.accent).wrappedValue = argb(UIColor($0).cgColor) })
    }
    private var preset: Binding<String> {
        Binding(get: { model.settings.design.preset }, set: { id in
            if let p = PRESETS.first(where: { $0.design.preset == id }) { model.settings.design = p.design }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Direction", "Направление"), selection: $model.settings.counterClockwise) {
                        Text(tr("Clockwise", "По часовой")).tag(false)
                        Text(tr("Counterclockwise", "Против часовой")).tag(true)
                    }
                    Picker(tr("“Now” position", "«Сейчас»"), selection: $model.settings.nowAtBottom) {
                        Text(tr("Top", "Вверху")).tag(false)
                        Text(tr("Bottom", "Внизу")).tag(true)
                    }
                    Picker(tr("Major events", "Крупные события"), selection: $model.settings.largeEventsOnTop) {
                        Text(tr("Below", "Снизу")).tag(false)
                        Text(tr("Above", "Сверху")).tag(true)
                    }
                }
                Section(tr("Calendars", "Календари")) {
                    if model.denied {
                        Text(tr("No calendar access — sample events are shown.", "Нет доступа к календарю — показаны примерные события."))
                        Button(tr("Open Settings", "Открыть Настройки")) {
                            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                        }
                    }
                    ForEach(model.calendars) { c in
                        Toggle(isOn: Binding(get: { model.settings.calendarFilter.allows(c.id) }, set: { _ in
                            model.settings.calendarFilter = model.settings.calendarFilter.toggled(c.id, all: Set(model.calendars.map(\.id)))
                        })) {
                            Label { Text(c.name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(cgColor: cg(c.color))) }
                        }
                    }
                }
                Section(tr("Style", "Стиль")) {
                    Picker(tr("Theme", "Тема"), selection: preset) {
                        ForEach(PRESETS, id: \.design.preset) { Text($0.name).tag($0.design.preset) }
                        if !PRESETS.contains(where: { $0.design.preset == model.settings.design.preset }) {
                            Text(tr("Custom", "Своя")).tag(model.settings.design.preset)
                        }
                    }
                    .accessibilityIdentifier("theme")
                    NavigationLink(tr("Fine tuning", "Тонкая настройка")) { designForm }
                }
                Section(tr("Space", "Космос")) {
                    Toggle(tr("Planet orbits", "Орбиты планет"), isOn: $model.settings.showOrbits)
                    Picker(tr("Earth orbit", "Орбита Земли"), selection: $model.settings.keplerOrbit) {
                        Text(tr("Uniform", "Равномерно")).tag(false)
                        Text(tr("Kepler", "Кеплер")).tag(true)
                    }
                    Picker(tr("What moves over time", "Что движется"), selection: $model.settings.arrowMoves) {
                        Text(tr("Wheel", "Круг")).tag(false)
                        Text(tr("Hand", "Стрелка")).tag(true)
                    }
                }
                Section {
                    NavigationLink(tr("Animation", "Анимация")) { motionForm }
                    Toggle(tr("Frame counter", "Счётчик кадров"), isOn: $model.hud)
                    Button(tr("Run speed test (22 s)", "Замерить скорость (22 с)")) { model.runBench() }
                }
            }
            .navigationTitle(tr("Settings", "Настройки"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func slider(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ fmt: String = "%.2f") -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(name); Spacer(); Text(String(format: fmt, v.wrappedValue)).foregroundStyle(.secondary).monospacedDigit() }
            Slider(value: v, in: r)
        }
    }

    private var designForm: some View {
        Form {
            Section {
                ColorPicker(tr("Accent color", "Главный цвет"), selection: accent, supportsOpacity: false)
                Picker(tr("Background", "Фон"), selection: design(\.backdrop)) {
                    ForEach(BACKDROPS.indices, id: \.self) { Text(BACKDROPS[$0].name).tag($0) }
                }
                Picker(tr("Font", "Шрифт"), selection: design(\.font)) { ForEach(FONTS.indices, id: \.self) { Text(FONTS[$0].name).tag($0) } }
                Picker(tr("Event colors", "Цвета событий"), selection: design(\.palette)) {
                    ForEach(PALETTE_NAMES.indices, id: \.self) { Text(PALETTE_NAMES[$0]).tag($0) }
                }
                Picker(tr("“Now” hand", "Стрелка"), selection: design(\.arrow)) { ForEach(ARROW_NAMES.indices, id: \.self) { Text(ARROW_NAMES[$0]).tag($0) } }
            }
            Section {
                Toggle(tr("Ring with a hole", "Кольцо с дыркой"), isOn: design(\.ring))
                if model.settings.design.ring {
                    slider(tr("Hole size", "Размер дырки"), design(\.hole), 0.05...0.7)
                    Toggle(tr("Hole outline", "Обвод дырки"), isOn: design(\.holeLine))
                }
                slider(tr("Gradient", "Градиент"), design(\.grad), 0...1)
                slider(tr("Color in fill", "Цвет в заливке"), design(\.tint), 0...1)
                slider(tr("Darker past", "Прошлое темнее"), design(\.pastDim), 0...1)
            }
            Section {
                slider(tr("Glow", "Свечение"), design(\.glow), 0...1)
                slider(tr("Grain", "Зерно"), design(\.grain), 0...1)
                slider(tr("Depth", "Объём"), design(\.volume), 0...1)
                slider(tr("Event outline", "Обводка событий"), design(\.outline), 0...1)
                Toggle(tr("Round events", "События-пилюли"), isOn: design(\.roundEvents))
                Toggle(tr("Stars", "Звёзды"), isOn: design(\.stars))
                Toggle(tr("Day rays", "Лучи по дням"), isOn: design(\.rays))
            }
        }
        .navigationTitle(tr("Fine tuning", "Тонкая настройка"))
    }

    private var motionForm: some View {
        Form {
            slider(tr("Inertia decay", "Затухание инерции"), $model.motion.friction, 1...15, "%.1f")
            slider(tr("Fling strength", "Сила броска"), $model.motion.launch, 0.3...2)
            slider(tr("Spring stiffness", "Жёсткость пружин"), $model.motion.spring, 8...40, "%.0f")
            slider(tr("Damping (lower = bouncier)", "Демпфирование"), $model.motion.damping, 0.4...1.2)
            slider(tr("Repeat-fling boost", "Разгон"), $model.motion.boost, 0...1.5)
            slider(tr("Two-finger rotation threshold", "Порог вращения"), $model.motion.rotThreshold, 0...30, "%.0f°")
            slider(tr("Threshold growth with zoom", "Рост порога с зумом"), $model.motion.rotZoomK, 0...60, "%.0f°")
            slider(tr("Finger catch-up", "Догон пальцев"), $model.motion.rotCatchUp, 4...40, "%.0f")
            Button(tr("Default animation", "Сбросить")) { model.motion = MotionSettings() }
        }
        .navigationTitle(tr("Animation", "Анимация"))
    }
}
