import SwiftUI
import AppKit
import UserNotifications

// MARK: - Calendario propio

/// Un evento del calendario de AlvidiNote. No tiene nada que ver con el calendario de Apple ni de Google:
/// se guarda en la carpeta de datos, en «calendario.json».
struct CalEvent: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String = ""
    var start: Date
    var end: Date
    var allDay: Bool = false
    var place: String = ""
    var notes: String = ""
    var color: String = "verde"
    /// Id de su etiqueta, si tiene.
    var tag: String?
    /// Aviso: minutos antes del evento (0 = a la hora). Sin valor, no avisa.
    var alert: Int?
    /// Repetición: "dia", "semana", "mes" o "año". Sin valor, no se repite.
    var repeatRule: String?
    var repeatUntil: Date?
    /// Días sueltos (aaaa-mm-dd) en los que este evento no se muestra, aunque le toque.
    var skipped: [String] = []
    /// Solo en memoria: si es una repetición de una serie, cuándo empieza esta repetición.
    var occurrenceOf: Date? = nil
    /// Solo en memoria: el día del calendario en el que se está mostrando.
    var shownOn: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, start, end, allDay, place, notes, color, tag, repeatRule, repeatUntil, skipped, alert
    }

    init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        place = try c.decodeIfPresent(String.self, forKey: .place) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "verde"
        tag = try c.decodeIfPresent(String.self, forKey: .tag)
        repeatRule = try c.decodeIfPresent(String.self, forKey: .repeatRule)
        repeatUntil = try c.decodeIfPresent(Date.self, forKey: .repeatUntil)
        skipped = try c.decodeIfPresent([String].self, forKey: .skipped) ?? []
        alert = try c.decodeIfPresent(Int.self, forKey: .alert)
    }

    var isSeries: Bool { repeatRule != nil }
}

/// Una etiqueta del calendario: la crea el usuario, con su nombre y su color.
struct CalTag: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var color: String = "azul"
}

/// Lo que se guarda en calendario.json.
private struct CalFile: Codable {
    var etiquetas: [CalTag] = []
    var eventos: [CalEvent] = []
}

enum EventColor {
    static let names = ["verde", "azul", "rojo", "naranja", "amarillo", "morado", "rosa", "gris"]
    static func color(_ name: String) -> Color {
        switch name {
        case "azul": return Color(red: 0.36, green: 0.62, blue: 0.93)
        case "rojo": return Color(red: 0.9, green: 0.3, blue: 0.3)
        case "amarillo": return Theme.yellow
        case "morado": return Color(red: 0.66, green: 0.5, blue: 0.9)
        case "gris": return Color.gray
        case "naranja": return Color(red: 0.95, green: 0.55, blue: 0.2)
        case "rosa": return Color(red: 0.93, green: 0.45, blue: 0.68)
        default: return Theme.green
        }
    }
}

@MainActor
final class CalendarStore: ObservableObject {
    @Published private(set) var events: [CalEvent] = []
    @Published private(set) var tags: [CalTag] = []
    /// Etiquetas que el usuario ha ocultado en la vista (no se guarda).
    @Published var hiddenTags: Set<String> = []
    /// El evento copiado con el botón derecho, listo para pegar en otro día.
    @Published var copied: CalEvent?
    @Published var errorMessage: String?
    private var file: URL?

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Carga los eventos de la carpeta de datos (se llama al abrir o cambiar de carpeta).
    func load(root: URL?) {
        file = root?.appendingPathComponent("calendario.json")
        defer { scheduleAlerts() }
        guard let file, let data = try? Data(contentsOf: file) else { events = []; tags = []; return }
        do {
            if let saved = try? Self.decoder.decode(CalFile.self, from: data) {
                events = saved.eventos
                tags = saved.etiquetas
            } else {
                // Formato anterior: solo la lista de eventos.
                events = try Self.decoder.decode([CalEvent].self, from: data)
                tags = []
            }
        } catch {
            events = []
            tags = []
            errorMessage = "No se pudo leer calendario.json: \(error.localizedDescription)"
        }
    }

    private func persist() {
        guard let file else { return }
        do {
            try Self.encoder.encode(CalFile(etiquetas: tags, eventos: events)).write(to: file, options: .atomic)
        } catch {
            errorMessage = "No se pudo guardar el calendario: \(error.localizedDescription)"
        }
        scheduleAlerts()
    }

    // Avisos

    private static let banner = AlertPresenter()

    /// Pide permiso a macOS para enseñar avisos (solo pregunta la primera vez).
    func requestAlertPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            FileHandle.standardError.write(Data("Avisos: permiso \(granted ? "concedido" : "no concedido") \(error?.localizedDescription ?? "")\n".utf8))
        }
    }

    /// Deja programados en macOS los avisos de los próximos dos meses. macOS los enseña aunque la app esté cerrada.
    func scheduleAlerts() {
        let center = UNUserNotificationCenter.current()
        center.delegate = Self.banner
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        var pending: [(date: Date, event: CalEvent)] = []
        for offset in 0..<62 {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            for e in events(on: day, includeHidden: true) {
                // Un aviso por evento (o por repetición): el día en que empieza.
                guard let minutes = e.alert, cal.isDate(e.start, inSameDayAs: day) else { continue }
                let base = e.allDay ? (cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day) : e.start
                let fire = base.addingTimeInterval(TimeInterval(-minutes * 60))
                if fire > now { pending.append((fire, e)) }
            }
        }
        center.removeAllPendingNotificationRequests()
        // macOS admite 64 avisos pendientes por app: se quedan los más cercanos.
        for item in pending.sorted(by: { $0.date < $1.date }).prefix(60) {
            let content = UNMutableNotificationContent()
            content.title = item.event.title.isEmpty ? "Evento" : item.event.title
            content.body = (item.event.allDay ? "Hoy, todo el día" : "A las " + Fecha.time.string(from: item.event.start))
                + (item.event.place.isEmpty ? "" : " · " + item.event.place)
            content.sound = .default
            let parts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: item.event.id + "-" + Self.dayKey(item.event.start), content: content, trigger: trigger))
        }
    }

    func save(_ event: CalEvent) {
        var e = event
        if e.end < e.start { e.end = e.start }
        if let i = events.firstIndex(where: { $0.id == e.id }) { events[i] = e } else { events.append(e) }
        persist()
    }

    func delete(_ id: String) {
        events.removeAll { $0.id == id }
        persist()
    }

    // Etiquetas

    func tag(_ id: String?) -> CalTag? { id.flatMap { id in tags.first { $0.id == id } } }

    /// El color con el que se pinta un evento: el de su etiqueta, o el suyo si no tiene.
    func color(of event: CalEvent) -> Color {
        EventColor.color(tag(event.tag)?.color ?? event.color)
    }

    @discardableResult
    func addTag(name: String, color: String) -> CalTag {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = CalTag(name: clean.isEmpty ? "Etiqueta" : clean, color: color)
        tags.append(tag)
        persist()
        return tag
    }

    func updateTag(_ tag: CalTag) {
        guard let i = tags.firstIndex(where: { $0.id == tag.id }), tags[i] != tag else { return }
        tags[i] = tag
        persist()
    }

    /// Borra la etiqueta; sus eventos se quedan, sin etiqueta.
    func deleteTag(_ id: String) {
        tags.removeAll { $0.id == id }
        hiddenTags.remove(id)
        for i in events.indices where events[i].tag == id { events[i].tag = nil }
        persist()
    }

    /// Eventos que tocan ese día (contando las repeticiones), primero los de todo el día y luego por hora.
    func events(on day: Date, includeHidden: Bool = false) -> [CalEvent] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        guard let next = cal.date(byAdding: .day, value: 1, to: start) else { return [] }
        var out: [CalEvent] = []
        for e in events {
            if !includeHidden, let t = e.tag, hiddenTags.contains(t) { continue }
            if e.repeatRule == nil {
                let hit = e.allDay
                    ? cal.startOfDay(for: e.start) <= start && cal.startOfDay(for: e.end) >= start
                    : e.start < next && (e.end > start || e.start >= start)
                if hit, !e.skipped.contains(Self.dayKey(start)) {
                    var copy = e
                    copy.shownOn = start
                    out.append(copy)
                }
            } else if !e.skipped.contains(Self.dayKey(start)), var occurrence = occurrence(of: e, covering: start) {
                occurrence.shownOn = start
                out.append(occurrence)
            }
        }
        return out.sorted { a, b in
            if a.allDay != b.allDay { return a.allDay }
            return a.start < b.start
        }
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// ¿Empieza una repetición de `e` justo ese día?
    private func repeats(_ e: CalEvent, on candidate: Date) -> Bool {
        let cal = Calendar.current
        let first = cal.startOfDay(for: e.start)
        guard candidate >= first else { return false }
        if let until = e.repeatUntil, candidate > cal.startOfDay(for: until) { return false }
        let a = cal.dateComponents([.month, .day], from: first)
        let b = cal.dateComponents([.month, .day], from: candidate)
        switch e.repeatRule {
        case "dia": return true
        case "semana": return (cal.dateComponents([.day], from: first, to: candidate).day ?? 1) % 7 == 0
        case "mes": return a.day == b.day
        case "año": return a.day == b.day && a.month == b.month
        default: return candidate == first
        }
    }

    /// La repetición de `e` que cae sobre ese día, con sus fechas ya movidas.
    private func occurrence(of e: CalEvent, covering day: Date) -> CalEvent? {
        let cal = Calendar.current
        let first = cal.startOfDay(for: e.start)
        let span = max(0, cal.dateComponents([.day], from: first, to: cal.startOfDay(for: e.end)).day ?? 0)
        for back in 0...span {
            guard let candidate = cal.date(byAdding: .day, value: -back, to: day), repeats(e, on: candidate) else { continue }
            let shift = cal.dateComponents([.day], from: first, to: candidate).day ?? 0
            var copy = e
            copy.start = cal.date(byAdding: .day, value: shift, to: e.start) ?? e.start
            copy.end = cal.date(byAdding: .day, value: shift, to: e.end) ?? e.end
            copy.occurrenceOf = copy.start
            return copy
        }
        return nil
    }

    /// Guarda los cambios hechos sobre una repetición: solo en ella o en toda la serie.
    func save(_ edited: CalEvent, original: CalEvent, onlyThis: Bool) {
        guard let i = events.firstIndex(where: { $0.id == original.id }) else { save(edited); return }
        if onlyThis {
            // Esta repetición sale de la serie (todos sus días) y pasa a ser un evento suelto.
            let cal = Calendar.current
            var day = cal.startOfDay(for: original.start)
            let last = cal.startOfDay(for: original.end)
            while day <= last {
                events[i].skipped.append(Self.dayKey(day))
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            var single = edited
            single.id = UUID().uuidString
            single.repeatRule = nil
            single.repeatUntil = nil
            single.skipped = []
            single.occurrenceOf = nil
            single.shownOn = nil
            if single.end < single.start { single.end = single.start }
            events.append(single)
        } else {
            var base = events[i]
            base.title = edited.title
            base.allDay = edited.allDay
            base.place = edited.place
            base.notes = edited.notes
            base.tag = edited.tag
            base.color = edited.color
            base.repeatRule = edited.repeatRule
            base.repeatUntil = edited.repeatUntil
            base.alert = edited.alert
            // Si se movió esta repetición, toda la serie se mueve lo mismo.
            base.start = base.start.addingTimeInterval(edited.start.timeIntervalSince(original.start))
            base.end = base.start.addingTimeInterval(max(0, edited.end.timeIntervalSince(edited.start)))
            events[i] = base
        }
        persist()
    }

    /// Pega el evento copiado en ese día: mismo título, hora, duración y etiqueta, como evento suelto.
    func paste(on day: Date) {
        guard let source = copied else { return }
        let cal = Calendar.current
        let shift = cal.dateComponents([.day], from: cal.startOfDay(for: source.start), to: cal.startOfDay(for: day)).day ?? 0
        var e = source
        e.id = UUID().uuidString
        e.start = cal.date(byAdding: .day, value: shift, to: source.start) ?? day
        e.end = cal.date(byAdding: .day, value: shift, to: source.end) ?? e.start
        e.repeatRule = nil
        e.repeatUntil = nil
        e.skipped = []
        e.occurrenceOf = nil
        e.shownOn = nil
        events.append(e)
        persist()
    }

    /// Quita el evento solo del día en el que se pulsó; el resto de días y repeticiones siguen.
    func deleteDay(_ original: CalEvent) {
        guard let i = events.firstIndex(where: { $0.id == original.id }) else { return }
        let key = Self.dayKey(original.shownOn ?? original.start)
        if !events[i].skipped.contains(key) { events[i].skipped.append(key) }
        persist()
    }

    func newEvent(on day: Date) -> CalEvent {
        let cal = Calendar.current
        let hour = min(cal.component(.hour, from: Date()) + 1, 23)
        let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        return CalEvent(start: start, end: start.addingTimeInterval(3600))
    }
}

/// Hace que el aviso se vea también con AlvidiNote abierto y en primer plano.
final class AlertPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

// MARK: - Fechas en español

private enum Fecha {
    static let locale = Locale(identifier: "es_ES")
    static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = locale
        f.dateFormat = format
        return f
    }
    static let month = formatter("LLLL yyyy")
    static let dayLong = formatter("EEEE d 'de' MMMM")
    static let dayShort = formatter("d MMM")
    static let weekday = formatter("EEE")
    static let monthShort = formatter("MMM")
    static let time = formatter("HH:mm")

    static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    static func timeRange(_ e: CalEvent) -> String {
        if e.allDay { return "Todo el día" }
        return time.string(from: e.start) + " – " + time.string(from: e.end)
    }
}

// MARK: - Pantalla

struct CalendarScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case month = "Mes", week = "Semana"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: CalendarStore
    @AppStorage("calendarioVista") private var modeRaw = Mode.month.rawValue
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var draft: EventDraft?
    @State private var showTags = false
    /// Vista de mes: la semana que está arriba del todo (0 = la semana de hoy). Se mueve al deslizar.
    @State private var topWeek: Int? = CalendarScreen.weekOfMonthStart(for: Date())
    /// Vista de semana: la semana que se ve.
    @State private var week = 0
    @State private var overGrid = false
    @State private var wheel = WheelMonitor()

    private var mode: Mode { Mode(rawValue: modeRaw) ?? .month }
    private static var cal: Calendar { Calendar.current }
    private var cal: Calendar { Calendar.current }
    /// Semanas que se pueden recorrer hacia atrás y hacia delante (unos diez años a cada lado).
    private static let range = -520...520

    var body: some View {
        content
            .onAppear {
                // En la vista de semana, la rueda pasa de semana en semana.
                wheel.start { delta in
                    guard mode == .week, overGrid, draft == nil, !showTags else { return false }
                    week += delta
                    return true
                }
            }
            .onDisappear { wheel.stop() }
            .navigationTitle("Calendario")
            .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
    }

    // MARK: Semanas

    /// El lunes (o primer día de la semana) de la semana número `index`, contando desde la de hoy.
    private static func weekStart(_ index: Int) -> Date {
        let today = cal.startOfDay(for: Date())
        let lead = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        return cal.date(byAdding: .day, value: index * 7 - lead, to: today) ?? today
    }

    private static func weekIndex(of date: Date) -> Int {
        let days = cal.dateComponents([.day], from: weekStart(0), to: cal.startOfDay(for: date)).day ?? 0
        return Int(floor(Double(days) / 7))
    }

    /// La semana en la que cae el día 1 del mes de `date`.
    private static func weekOfMonthStart(for date: Date) -> Int {
        weekIndex(of: cal.dateInterval(of: .month, for: date)?.start ?? date)
    }

    private func days(ofWeek index: Int) -> [Date] {
        let start = Self.weekStart(index)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    /// El mes que manda en pantalla: el del centro de lo que se ve.
    private var shownMonth: Date {
        cal.date(byAdding: .day, value: 3, to: Self.weekStart((topWeek ?? 0) + 2)) ?? Date()
    }

    private var title: String {
        if mode == .month { return Fecha.capitalized(Fecha.month.string(from: shownMonth)) }
        let d = days(ofWeek: week)
        guard let a = d.first, let b = d.last else { return "" }
        return Fecha.dayShort.string(from: a) + " – " + Fecha.dayShort.string(from: b) + " " + String(cal.component(.year, from: b))
    }

    private func step(_ delta: Int) {
        if mode == .month {
            let target = cal.date(byAdding: .month, value: delta, to: shownMonth) ?? shownMonth
            withAnimation(.easeInOut(duration: 0.3)) { topWeek = Self.weekOfMonthStart(for: target) }
        } else {
            week += delta
        }
    }

    private func goToday() {
        selected = cal.startOfDay(for: Date())
        week = 0
        withAnimation(.easeInOut(duration: 0.3)) { topWeek = Self.weekOfMonthStart(for: Date()) }
    }

    private func create(on day: Date) {
        draft = EventDraft(event: store.newEvent(on: day), isNew: true)
    }

    // MARK: Vista

    private var header: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 26, weight: .bold))
            Spacer()
            Button { showTags.toggle() } label: { Label("Etiquetas", systemImage: "tag") }
                .popover(isPresented: $showTags, arrowEdge: .bottom) { TagManager().environmentObject(store) }
            Picker("Vista", selection: $modeRaw) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 0) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.help("Anterior")
                Button("Hoy") { goToday() }
                Button { step(1) } label: { Image(systemName: "chevron.right") }.help("Siguiente")
            }
            Button { create(on: selected) } label: { Label("Nuevo evento", systemImage: "plus") }
                .buttonStyle(.borderedProminent).tint(Theme.green)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
    }

    private var content: some View {
        let today = cal.startOfDay(for: Date())
        return VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(days(ofWeek: 0), id: \.self) { day in
                            Text(Fecha.capitalized(Fecha.weekday.string(from: day)).replacingOccurrences(of: ".", with: ""))
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.bottom, 6)
                        }
                    }
                    GeometryReader { geo in
                        if mode == .month {
                            monthScroll(today, geo.size.height)
                        } else {
                            weekRow(week, today, height: geo.size.height, month: nil)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18)))
                    .onHover { overGrid = $0 }
                }
                .padding(.leading, 20).padding(.trailing, 12).padding(.bottom, 16)
                Divider()
                VStack(spacing: 0) {
                    MiniMonth(selected: selected) { day in
                        selected = day
                        week = Self.weekIndex(of: day)
                        withAnimation(.easeInOut(duration: 0.3)) { topWeek = Self.weekOfMonthStart(for: day) }
                    }
                    .padding(14)
                    Divider()
                    DayPanel(day: selected, events: store.events(on: selected),
                             onOpen: { draft = EventDraft(event: $0, isNew: false) },
                             onNew: { create(on: selected) })
                }
                .frame(width: 270)
            }
        }
    }

    /// Vista de mes: una tira larga de semanas por la que se desliza con suavidad, como en el Calendario de Apple.
    private func monthScroll(_ today: Date, _ total: CGFloat) -> some View {
        let height = max(60, total / 6)
        let month = shownMonth
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(Self.range, id: \.self) { index in
                    weekRow(index, today, height: height, month: month).id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $topWeek, anchor: .top)
        .scrollIndicators(.never)
    }

    private func weekRow(_ index: Int, _ today: Date, height: CGFloat, month: Date?) -> some View {
        let perLine: CGFloat = mode == .month ? 19 : 34
        let lines = max(1, Int((height - 36) / perLine))
        return HStack(spacing: 0) {
            ForEach(days(ofWeek: index), id: \.self) { day in
                cell(day, today, lines, month)
            }
        }
        .frame(height: height)
    }

    private func cell(_ day: Date, _ today: Date, _ lines: Int, _ month: Date?) -> some View {
        let dimmed = month.map { !cal.isDate(day, equalTo: $0, toGranularity: .month) } ?? false
        return DayCell(day: day, dimmed: dimmed, isToday: day == today, isSelected: day == selected,
                       events: store.events(on: day), lines: lines, detailed: mode == .week,
                       onOpen: { draft = EventDraft(event: $0, isNew: false) })
            .contentShape(Rectangle())
            .onTapGesture { selected = day }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                selected = day
                create(on: day)
            })
            .contextMenu {
                Button { selected = day; create(on: day) } label: { Label("Nuevo evento", systemImage: "plus") }
                Button { selected = day; store.paste(on: day) } label: { Label("Pegar", systemImage: "doc.on.clipboard") }
                    .disabled(store.copied == nil)
            }
    }
}

/// Escucha la rueda del ratón o el trackpad y avisa cada vez que se ha «pasado» una semana.
final class WheelMonitor {
    private var monitor: Any?
    private var acc: CGFloat = 0

    /// `handler` recibe +1 (hacia delante) o -1 (hacia atrás) y devuelve si se ha hecho cargo.
    func start(_ handler: @escaping (Int) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 60)
            guard dy != 0 else { return event }
            // Si no estamos sobre el calendario, el evento sigue su camino.
            if !handler(0) { self.acc = 0; return event }
            self.acc += dy
            let threshold: CGFloat = 60
            while self.acc >= threshold { _ = handler(-1); self.acc -= threshold }
            while self.acc <= -threshold { _ = handler(1); self.acc += threshold }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        acc = 0
    }

    deinit { stop() }
}

/// Un día en la rejilla: su número y los eventos que caben.
private struct DayCell: View {
    let day: Date
    let dimmed: Bool
    let isToday: Bool
    let isSelected: Bool
    let events: [CalEvent]
    let lines: Int
    let detailed: Bool
    let onOpen: (CalEvent) -> Void
    @EnvironmentObject var store: CalendarStore

    var body: some View {
        let shown = events.count > lines ? Array(events.prefix(max(0, lines - 1))) : events
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
            Text(String(Calendar.current.component(.day, from: day)))
                .font(.callout.weight(isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Color(nsColor: .windowBackgroundColor) : (dimmed ? Color.secondary.opacity(0.55) : Color.primary))
                .frame(minWidth: 24, minHeight: 24)
                .background(Circle().fill(isToday ? Theme.green : Color.clear))
            // El día 1 lleva el nombre del mes, para no perderse al deslizar.
            if Calendar.current.component(.day, from: day) == 1 {
                Text(Fecha.monthShort.string(from: day).replacingOccurrences(of: ".", with: "")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            }
            ForEach(shown) { event in
                Button { onOpen(event) } label: {
                    HStack(alignment: .top, spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5).fill(store.color(of: event)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                // En el mes, los eventos con hora la llevan delante.
                                if !detailed && !event.allDay && Calendar.current.isDate(event.start, inSameDayAs: day) {
                                    Text(Fecha.time.string(from: event.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(event.title.isEmpty ? "Sin título" : event.title).font(.caption).lineLimit(1)
                            }
                            if detailed { Text(Fecha.timeRange(event)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 1.5).padding(.trailing, 3)
                    .frame(height: detailed ? 30 : 16)
                    .background(RoundedRectangle(cornerRadius: 3).fill(store.color(of: event).opacity(0.16)))
                    .opacity(dimmed ? 0.6 : 1)
                }
                .buttonStyle(.plain)
                .help(event.title + " · " + Fecha.timeRange(event))
                .eventMenu(event, onEdit: { onOpen(event) })
            }
            if events.count > shown.count {
                Text("y \(events.count - shown.count) más").font(.caption2).foregroundStyle(.secondary).padding(.leading, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        // El cuadradito ocupa toda su casilla: así el fondo y los bordes forman una rejilla limpia.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isSelected ? Theme.green.opacity(0.14) : (dimmed ? Color.black.opacity(0.12) : Color.primary.opacity(0.03)))
        .overlay(Rectangle().stroke(isSelected ? Theme.green.opacity(0.8) : Color.primary.opacity(0.14), lineWidth: isSelected ? 1.5 : 0.5))
    }
}

/// Una fila con un evento: color, título y hora.
private struct EventRow: View {
    let event: CalEvent
    @EnvironmentObject var store: CalendarStore
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(store.color(of: event)).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title.isEmpty ? "Sin título" : event.title).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Text(Fecha.timeRange(event))
                    if event.isSeries { Image(systemName: "repeat") }
                    if event.alert != nil { Image(systemName: "bell") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !event.place.isEmpty { Text(event.place).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let tag = store.tag(event.tag) {
                Text(tag.name).font(.caption2.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(EventColor.color(tag.color).opacity(0.25)))
            }
        }
        .padding(8)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .contentShape(Rectangle())
    }
}

/// A la derecha: todo lo del día elegido.
private struct DayPanel: View {
    let day: Date
    let events: [CalEvent]
    let onOpen: (CalEvent) -> Void
    let onNew: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(.headline)
                if events.isEmpty {
                    Text("Nada este día.").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(events) { event in
                    Button { onOpen(event) } label: { EventRow(event: event) }.buttonStyle(.plain)
                        .eventMenu(event, onEdit: { onOpen(event) })
                }
                Button { onNew() } label: { Label("Nuevo evento este día", systemImage: "plus") }
                    .buttonStyle(.borderless)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Mes pequeño para moverse rápido

/// Un mes en pequeño: flechas para cambiar de mes, hoy marcado y un punto en los días con eventos.
struct MiniMonth: View {
    let selected: Date
    let onPick: (Date) -> Void
    @EnvironmentObject var store: CalendarStore
    @State private var month = Date()

    private var cal: Calendar { Calendar.current }

    private var days: [Date] {
        guard let first = cal.dateInterval(of: .month, for: month)?.start else { return [] }
        let start = cal.startOfDay(for: first)
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        return (0..<42).compactMap { cal.date(byAdding: .day, value: $0 - lead, to: start) }
    }

    var body: some View {
        let shown = days
        let today = cal.startOfDay(for: Date())
        VStack(spacing: 6) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                Text(Fecha.month.string(from: month)).font(.callout.weight(.medium))
                    .onTapGesture { month = Date(); onPick(today) }
                    .help("Volver a hoy")
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
            }
            HStack(spacing: 0) {
                ForEach(Array(shown.prefix(7)), id: \.self) { day in
                    Text(Fecha.weekday.string(from: day).replacingOccurrences(of: ".", with: ""))
                        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<6, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(Array(shown.dropFirst(row * 7).prefix(7)), id: \.self) { day in
                        dayButton(day, today)
                    }
                }
            }
        }
        .onChange(of: selected) { _, new in
            if !cal.isDate(new, equalTo: month, toGranularity: .month) { month = new }
        }
        .onAppear { month = selected }
    }

    private func shift(_ delta: Int) {
        month = cal.date(byAdding: .month, value: delta, to: month) ?? month
    }

    private func dayButton(_ day: Date, _ today: Date) -> some View {
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isToday = day == today
        let isSelected = cal.isDate(day, inSameDayAs: selected)
        let busy = !store.events(on: day).isEmpty
        return Button { onPick(day) } label: {
            VStack(spacing: 1) {
                Text(String(cal.component(.day, from: day)))
                    .font(.callout.weight(isToday || isSelected ? .bold : .regular))
                    .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary : Color.secondary.opacity(0.5)))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(isToday ? Theme.green : (isSelected ? Color.primary.opacity(0.15) : Color.clear)))
                Circle().fill(busy ? Theme.green.opacity(inMonth ? 0.9 : 0.4) : Color.clear).frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Botón derecho sobre un evento

private struct EventMenu: ViewModifier {
    let event: CalEvent
    let onEdit: () -> Void
    @EnvironmentObject var store: CalendarStore

    func body(content: Content) -> some View {
        let several = event.isSeries || !Calendar.current.isDate(event.start, inSameDayAs: event.end)
        content.contextMenu {
            Button { onEdit() } label: { Label("Editar", systemImage: "pencil") }
            Button { store.copied = event } label: { Label("Copiar", systemImage: "doc.on.doc") }
            Divider()
            if several {
                Button(role: .destructive) { store.deleteDay(event) } label: { Label("Eliminar solo este día", systemImage: "trash") }
                Button(role: .destructive) { store.delete(event.id) } label: {
                    Label(event.isSeries ? "Eliminar todos los días y repeticiones" : "Eliminar el evento entero", systemImage: "trash.slash")
                }
            } else {
                Button(role: .destructive) { store.delete(event.id) } label: { Label("Eliminar", systemImage: "trash") }
            }
        }
    }
}

private extension View {
    func eventMenu(_ event: CalEvent, onEdit: @escaping () -> Void) -> some View {
        modifier(EventMenu(event: event, onEdit: onEdit))
    }
}

// MARK: - Etiquetas

/// Crear, renombrar, recolorear, ocultar y borrar etiquetas.
private struct TagManager: View {
    @EnvironmentObject var store: CalendarStore
    @State private var newName = ""
    @State private var newColor = "azul"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Etiquetas").font(.headline)
            if store.tags.isEmpty {
                Text("Todavía no hay ninguna. Crea la primera aquí abajo.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(store.tags) { tag in
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(
                        get: { !store.hiddenTags.contains(tag.id) },
                        set: { if $0 { store.hiddenTags.remove(tag.id) } else { store.hiddenTags.insert(tag.id) } }))
                        .toggleStyle(.checkbox).labelsHidden().help("Mostrar u ocultar sus eventos")
                    TextField("Nombre", text: Binding(get: { tag.name }, set: { var t = tag; t.name = $0; store.updateTag(t) }))
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(EventColor.color(tag.color).opacity(0.3)))
                    Button { store.deleteTag(tag.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Borrar la etiqueta (sus eventos se quedan)")
                }
                ColorSwatches(selected: tag.color, size: 13) { name in var t = tag; t.color = name; store.updateTag(t) }
                    .padding(.leading, 28).padding(.bottom, 4)
            }
            Divider()
            ColorSwatches(selected: newColor) { newColor = $0 }
            HStack {
                TextField("Nueva etiqueta", text: $newName)
                    .onSubmit { add() }
                Button("Crear") { add() }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
    }

    private func add() {
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.addTag(name: newName, color: newColor)
        newName = ""
    }
}

/// Fila de círculos para elegir un color.
struct ColorSwatches: View {
    let selected: String
    var size: CGFloat = 18
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(EventColor.names, id: \.self) { name in
                Circle().fill(EventColor.color(name)).frame(width: size, height: size)
                    .overlay(Circle().stroke(Color.primary, lineWidth: selected == name ? 2 : 0).padding(-3))
                    .contentShape(Circle())
                    .onTapGesture { onPick(name) }
                    .help(name.capitalized)
            }
        }
    }
}

// MARK: - Crear y editar eventos

struct EventDraft: Identifiable {
    let id = UUID()
    var event: CalEvent
    let isNew: Bool
    /// Cómo estaba al abrirlo, para saber qué se movió.
    let original: CalEvent

    init(event: CalEvent, isNew: Bool) {
        self.event = event
        self.isNew = isNew
        self.original = event
    }
}

struct EventEditor: View {
    @EnvironmentObject var store: CalendarStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: EventDraft
    @State private var confirmDelete = false
    @State private var askSaveScope = false
    @State private var askDeleteScope = false

    /// Dura más de un día: al borrar se puede quitar solo el día pulsado.
    private var coversSeveralDays: Bool {
        !Calendar.current.isDate(draft.original.start, inSameDayAs: draft.original.end)
    }

    /// Es una repetición de una serie que ya existía: hay que preguntar si el cambio es para una o para todas.
    private var isOccurrence: Bool { !draft.isNew && draft.original.isSeries && draft.original.occurrenceOf != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Título del evento", text: $draft.event.title)
                .textFieldStyle(.plain).font(.title2.weight(.semibold))
            Divider()
            Form {
                Toggle("Todo el día", isOn: $draft.event.allDay)
                DatePicker("Empieza", selection: $draft.event.start, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                DatePicker("Termina", selection: $draft.event.end, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                LabeledContent("Etiqueta") {
                    // Las etiquetas se eligen pulsando su pastilla; pulsar otra vez la quita.
                    VStack(alignment: .leading, spacing: 6) {
                        if store.tags.isEmpty { Text("Créalas con el botón Etiquetas del calendario").foregroundStyle(.secondary) }
                        ForEach(store.tags) { t in
                            let on = draft.event.tag == t.id
                            HStack(spacing: 6) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                Text(t.name).lineLimit(1)
                            }
                            .font(.callout.weight(on ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Capsule().fill(EventColor.color(t.color).opacity(on ? 0.85 : 0.25)))
                            .contentShape(Capsule())
                            .onTapGesture { draft.event.tag = on ? nil : t.id }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Picker("Aviso", selection: $draft.event.alert) {
                    Text("Sin aviso").tag(Int?.none)
                    Text("A la hora").tag(Int?.some(0))
                    Text("5 minutos antes").tag(Int?.some(5))
                    Text("15 minutos antes").tag(Int?.some(15))
                    Text("30 minutos antes").tag(Int?.some(30))
                    Text("1 hora antes").tag(Int?.some(60))
                    Text("1 día antes").tag(Int?.some(1440))
                }
                .onChange(of: draft.event.alert) { _, value in
                    if value != nil { store.requestAlertPermission() }
                }
                Picker("Repetir", selection: $draft.event.repeatRule) {
                    Text("No se repite").tag(String?.none)
                    Text("Cada día").tag(String?.some("dia"))
                    Text("Cada semana").tag(String?.some("semana"))
                    Text("Cada mes").tag(String?.some("mes"))
                    Text("Cada año").tag(String?.some("año"))
                }
                if draft.event.repeatRule != nil {
                    Toggle("Tiene fecha final", isOn: Binding(
                        get: { draft.event.repeatUntil != nil },
                        set: { draft.event.repeatUntil = $0 ? (Calendar.current.date(byAdding: .month, value: 3, to: draft.event.start) ?? draft.event.start) : nil }))
                    if draft.event.repeatUntil != nil {
                        DatePicker("Se repite hasta", selection: Binding(
                            get: { draft.event.repeatUntil ?? draft.event.start },
                            set: { draft.event.repeatUntil = $0 }), displayedComponents: [.date])
                    }
                }
                TextField("Lugar", text: $draft.event.place)
                TextField("Notas", text: $draft.event.notes, axis: .vertical).lineLimit(3...6)
            }
            HStack {
                if !draft.isNew {
                    Button("Eliminar", role: .destructive) {
                        if isOccurrence || coversSeveralDays { askDeleteScope = true } else { confirmDelete = true }
                    }
                }
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    if isOccurrence {
                        askSaveScope = true
                    } else {
                        var e = draft.event
                        e.occurrenceOf = nil
                        e.shownOn = nil
                        store.save(e)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(Theme.green)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: draft.event.start) { old, new in
            // Al mover el inicio, el final se mueve con él para conservar la duración.
            draft.event.end = new.addingTimeInterval(max(0, draft.event.end.timeIntervalSince(old)))
        }
        .confirmationDialog("¿Eliminar «\(draft.event.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar el evento", role: .destructive) {
                store.delete(draft.event.id)
                dismiss()
            }
        } message: {
            Text("No se puede deshacer.")
        }
        .confirmationDialog("Este evento se repite", isPresented: $askSaveScope, titleVisibility: .visible) {
            Button("Solo este evento") { store.save(draft.event, original: draft.original, onlyThis: true); dismiss() }
            Button("Todos los eventos de la serie") { store.save(draft.event, original: draft.original, onlyThis: false); dismiss() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("¿El cambio es solo para este día o para todas las repeticiones?")
        }
        .confirmationDialog("¿Qué quieres eliminar?", isPresented: $askDeleteScope, titleVisibility: .visible) {
            Button("Solo este día (\(Fecha.dayShort.string(from: draft.original.shownOn ?? draft.original.start)))", role: .destructive) {
                store.deleteDay(draft.original); dismiss()
            }
            Button(draft.original.isSeries ? "Todos los días y repeticiones" : "El evento entero", role: .destructive) {
                store.delete(draft.original.id); dismiss()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Puedes quitar solo el día que has pulsado, o todo.")
        }
    }
}

// MARK: - «Hoy» en Inicio

/// Lo que hay hoy en el calendario (o el día que se elija en el mes pequeño), para la pantalla de Inicio.
struct TodayEvents: View {
    @EnvironmentObject var store: CalendarStore
    @EnvironmentObject var model: AppModel
    @State private var draft: EventDraft?
    @State private var day = Calendar.current.startOfDay(for: Date())

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let events = store.events(on: day)
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if day == today { Text("Hoy").font(.headline).foregroundStyle(.secondary) }
                    Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(day == today ? .callout : .headline)
                        .foregroundStyle(day == today ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                    Spacer()
                    Button("Añadir") { draft = EventDraft(event: store.newEvent(on: day), isNew: true) }.buttonStyle(.borderless)
                    Button("Ver calendario") { model.route = .calendar }.buttonStyle(.borderless)
                }
                if events.isEmpty {
                    Text(day == today ? "No tienes nada hoy." : "Nada este día.").foregroundStyle(.tertiary).padding(.vertical, 4)
                }
                ForEach(events) { event in
                    Button { draft = EventDraft(event: event, isNew: false) } label: { EventRow(event: event) }.buttonStyle(.plain)
                        .eventMenu(event, onEdit: { draft = EventDraft(event: event, isNew: false) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MiniMonth(selected: day) { day = $0 }
                .frame(width: 230)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
        }
        .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
    }
}
