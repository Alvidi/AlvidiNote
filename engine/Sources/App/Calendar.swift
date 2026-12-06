import SwiftUI
import AppKit
import EventKit
import UniformTypeIdentifiers

// MARK: - Calendario: los calendarios que ya tiene el Mac (Google, iCloud…)

/// Un evento tal como lo usa la interfaz. Por debajo es un evento del calendario del sistema:
/// lo que se escribe aquí va a la cuenta (Google, iCloud…) y de ahí al iPhone.
struct CalEvent: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var title: String = ""
    var start: Date
    var end: Date
    var allDay: Bool = false
    var place: String = ""
    var notes: String = ""
    /// El calendario al que pertenece (hace de etiqueta): su identificador.
    var tag: String?
    /// Aviso: minutos antes del evento (0 = a la hora). Sin valor, no avisa.
    var alert: Int?
    /// Repetición: "dia", "semana", "mes" o "año". Sin valor, no se repite.
    var repeatRule: String?
    var repeatUntil: Date?
    /// El día del calendario en el que se está mostrando.
    var shownOn: Date? = nil
    /// El evento del sistema del que sale (nulo si todavía no se ha guardado).
    var ek: EKEvent? = nil
    /// No es un evento del sistema: es una fila de una base de datos con fecha, y abre esa página.
    var page: String? = nil

    init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    var isSeries: Bool { ek?.hasRecurrenceRules ?? false }
}

/// Un calendario del sistema, que aquí hace de etiqueta: nombre, color y cuenta.
struct CalTag: Identifiable, Equatable {
    let id: String
    let name: String
    let color: Color
    let account: String
    let editable: Bool
}

@MainActor
final class CalendarStore: ObservableObject {
    private let ek = EKEventStore()
    @Published private(set) var status = EKEventStore.authorizationStatus(for: .event)
    /// Sube cuando cambia algo en los calendarios (también desde el iPhone o desde Google).
    @Published private(set) var revision = 0
    @Published var errorMessage: String?
    /// Calendarios que el usuario ha ocultado en la vista.
    @Published var hiddenTags: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "calendariosOcultos") ?? []) {
        didSet { UserDefaults.standard.set(Array(hiddenTags), forKey: "calendariosOcultos") }
    }
    /// El evento copiado con el botón derecho, listo para pegar en otro día.
    @Published var copied: CalEvent?
    /// El evento que se está arrastrando a otro día (no hace falta repintar por él).
    var dragging: CalEvent?

    // Fechas de las bases de datos conectadas al calendario. Solo se ven aquí: no se escriben en el calendario del sistema.
    private var linked: [String: [CalEvent]] = [:]
    private var linkedFlat: [CalEvent] = []
    private(set) var linkedTags: [CalTag] = []
    /// Cómo se abre una página (lo pone la app).
    var openPage: ((String) -> Void)?
    /// Un día al que el calendario tiene que saltar en cuanto se abra (desde la búsqueda).
    @Published var jump: Date?

    func setLinked(_ events: [CalEvent], tags: [CalTag]) {
        guard events != linkedFlat || tags != linkedTags else { return }
        linkedFlat = events
        linkedTags = tags
        linked = Dictionary(grouping: events) { Self.dayKey($0.start) }
        revision += 1
    }

    /// Si es una fila de una base de datos, abre su página y devuelve true.
    func openLinked(_ event: CalEvent) -> Bool {
        guard let page = event.page else { return false }
        openPage?(page)
        return true
    }

    /// Eventos cuyo título, lugar o notas contienen el texto: desde hace un mes hasta dentro de dos años.
    func search(_ text: String, limit: Int = 8) -> [CalEvent] {
        let q = Self.fold(text)
        guard !q.isEmpty else { return [] }
        var out = linkedFlat.filter { Self.fold($0.title).contains(q) }
        if hasAccess {
            let cal = Calendar.current
            let from = cal.date(byAdding: .month, value: -1, to: Date()) ?? Date()
            let to = cal.date(byAdding: .month, value: 24, to: Date()) ?? Date()
            var seen: Set<String> = []
            for e in ek.events(matching: ek.predicateForEvents(withStart: from, end: to, calendars: nil)) {
                guard e.calendar?.allowsContentModifications ?? true,
                      Self.fold((e.title ?? "") + " " + (e.location ?? "") + " " + (e.notes ?? "")).contains(q) else { continue }
                // Un evento que se repite sale una vez: la primera que toque.
                let key = e.eventIdentifier ?? UUID().uuidString
                guard seen.insert(key).inserted else { continue }
                out.append(convert(e, shownOn: cal.startOfDay(for: e.startDate ?? Date())))
            }
        }
        let now = Date().addingTimeInterval(-86400)
        // Primero lo que viene, de más cerca a más lejos; luego lo pasado.
        out.sort { a, b in
            let fa = a.start >= now, fb = b.start >= now
            if fa != fb { return fa }
            return fa ? a.start < b.start : a.start > b.start
        }
        return Array(out.prefix(limit))
    }

    /// Eventos ya leídos, por mes y por día, para no preguntar al sistema en cada casilla.
    private var cache: [String: [String: [CalEvent]]] = [:]
    /// Ids cortos que se han dado a los agentes → id completo del evento.
    fileprivate var agentIds: [String: String] = [:]
    private var observers: [NSObjectProtocol] = []

    init() {
        observers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: ek, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.invalidate() }
        })
        // Si el permiso se cambia en Ajustes del Sistema, se nota al volver a la app.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let now = EKEventStore.authorizationStatus(for: .event)
                if now != self.status { self.status = now; self.invalidate() }
            }
        })
    }

    /// Los eventos ya no se guardan en la carpeta de datos; se conserva para no cambiar quien la llama.
    func load(root: URL?) {}

    private func invalidate() {
        cache.removeAll()
        revision += 1
        if let center = prefetchCenter { prefetch(around: center) }
    }

    private static func monthKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)"
    }

    private var prefetchQueue: [Date] = []
    private var prefetching = false
    private var prefetchCenter: Date?

    /// Va leyendo, en los ratos libres, los meses de alrededor: así al deslizar ya están en memoria
    /// y no hay que parar a preguntarle al sistema en mitad del movimiento.
    func prefetch(around date: Date, months: Int = 14) {
        guard hasAccess else { return }
        prefetchCenter = date
        let cal = Calendar.current
        var order: [Date] = []
        for distance in 0...months {
            for sign in (distance == 0 ? [1] : [1, -1]) {
                if let m = cal.date(byAdding: .month, value: distance * sign, to: date) { order.append(m) }
            }
        }
        prefetchQueue = order.filter { cache[Self.monthKey($0)] == nil }
        if !prefetching, !prefetchQueue.isEmpty { prefetching = true; prefetchNext() }
    }

    private func prefetchNext() {
        while let next = prefetchQueue.first, cache[Self.monthKey(next)] != nil { prefetchQueue.removeFirst() }
        guard let next = prefetchQueue.first else { prefetching = false; return }
        prefetchQueue.removeFirst()
        cache[Self.monthKey(next)] = loadMonth(containing: next)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000)
            self?.prefetchNext()
        }
    }

    // Permiso

    var hasAccess: Bool { status == .fullAccess }
    var wasDenied: Bool { status == .denied || status == .restricted || status == .writeOnly }

    func requestAccess() {
        ek.requestFullAccessToEvents { [weak self] granted, error in
            FileHandle.standardError.write(Data("Calendario: permiso \(granted ? "concedido" : "no concedido") \(error?.localizedDescription ?? "")\n".utf8))
            guard let self else { return }
            Task { @MainActor in
                self.status = EKEventStore.authorizationStatus(for: .event)
                self.invalidate()
            }
        }
    }

    static func openInternetAccounts() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
    }

    // Calendarios (hacen de etiquetas)

    private var calendars: [EKCalendar] { hasAccess ? ek.calendars(for: .event) : [] }

    var tags: [CalTag] {
        calendars.map { c in
            CalTag(id: c.calendarIdentifier, name: c.title, color: Color(nsColor: c.color ?? .systemGray),
                   account: c.source?.title ?? "Otros", editable: c.allowsContentModifications)
        }
        .sorted { ($0.account, $0.name) < ($1.account, $1.name) } + linkedTags
    }

    /// Los calendarios agrupados por cuenta (cada cuenta de Google es una).
    var accounts: [(title: String, tags: [CalTag])] {
        Dictionary(grouping: tags, by: \.account).map { (title: $0.key, tags: $0.value) }.sorted { $0.title < $1.title }
    }

    func tag(_ id: String?) -> CalTag? { id.flatMap { id in tags.first { $0.id == id } } }

    func color(of event: CalEvent) -> Color {
        if let c = event.ek?.calendar?.color { return Color(nsColor: c) }
        return tag(event.tag)?.color ?? Theme.green
    }

    /// Crea un calendario nuevo en la misma cuenta que el calendario por defecto. Devuelve el error, si lo hay.
    func createCalendar(named name: String) -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard let source = ek.defaultCalendarForNewEvents?.source ?? ek.sources.first else { return "No hay ninguna cuenta de calendario en este Mac." }
        let calendar = EKCalendar(for: .event, eventStore: ek)
        calendar.title = clean
        calendar.source = source
        do {
            try ek.saveCalendar(calendar, commit: true)
            invalidate()
            return nil
        } catch {
            return "«\(source.title)» no deja crear calendarios desde aquí. Si es de Google, créalo en la web de Google Calendar y aparecerá solo."
        }
    }

    // Eventos

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func convert(_ e: EKEvent, shownOn day: Date) -> CalEvent {
        var out = CalEvent(start: e.startDate ?? day, end: e.endDate ?? day)
        out.id = (e.eventIdentifier ?? UUID().uuidString) + "|" + String(Int(out.start.timeIntervalSince1970))
        out.title = e.title ?? ""
        out.allDay = e.isAllDay
        out.place = e.location ?? ""
        out.notes = e.notes ?? ""
        out.tag = e.calendar?.calendarIdentifier
        if let alarm = e.alarms?.first, alarm.absoluteDate == nil { out.alert = max(0, Int(-alarm.relativeOffset / 60)) }
        if let rule = e.recurrenceRules?.first {
            switch rule.frequency {
            case .daily: out.repeatRule = "dia"
            case .weekly: out.repeatRule = "semana"
            case .monthly: out.repeatRule = "mes"
            case .yearly: out.repeatRule = "año"
            @unknown default: out.repeatRule = nil
            }
            out.repeatUntil = rule.recurrenceEnd?.endDate
        }
        out.shownOn = day
        out.ek = e
        return out
    }

    /// Lee del sistema todos los eventos de ese mes y los reparte por días.
    private func loadMonth(containing date: Date) -> [String: [CalEvent]] {
        let cal = Calendar.current
        guard let interval = cal.dateInterval(of: .month, for: date) else { return [:] }
        let predicate = ek.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        var byDay: [String: [CalEvent]] = [:]
        for e in ek.events(matching: predicate) {
            guard let start = e.startDate, let end = e.endDate else { continue }
            var day = max(cal.startOfDay(for: start), interval.start)
            // Un evento de varios días aparece en cada uno de ellos.
            while day < interval.end, day <= end {
                if !(day == end && day > start) { byDay[Self.dayKey(day), default: []].append(convert(e, shownOn: day)) }
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        for key in byDay.keys {
            byDay[key]?.sort { a, b in
                if a.allDay != b.allDay { return a.allDay }
                return a.start < b.start
            }
        }
        return byDay
    }

    /// Eventos que tocan ese día, primero los de todo el día y luego por hora.
    func events(on day: Date, includeHidden: Bool = false) -> [CalEvent] {
        let mine = linked[Self.dayKey(day)] ?? []
        var all = mine
        if hasAccess {
            let monthKey = Self.monthKey(day)
            if cache[monthKey] == nil { cache[monthKey] = loadMonth(containing: day) }
            all += cache[monthKey]?[Self.dayKey(day)] ?? []
        }
        return includeHidden ? all : all.filter { e in e.tag.map { !hiddenTags.contains($0) } ?? true }
    }

    func newEvent(on day: Date) -> CalEvent {
        let cal = Calendar.current
        let hour = min(cal.component(.hour, from: Date()) + 1, 23)
        let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        var e = CalEvent(start: start, end: start.addingTimeInterval(3600))
        let preferred = ek.defaultCalendarForNewEvents
        e.tag = (preferred?.allowsContentModifications == true ? preferred : calendars.first { $0.allowsContentModifications })?.calendarIdentifier
        return e
    }

    private static func frequency(_ rule: String) -> EKRecurrenceFrequency {
        switch rule {
        case "dia": return .daily
        case "mes": return .monthly
        case "año": return .yearly
        default: return .weekly
        }
    }

    /// Guarda el evento en su calendario. `future`: si es una repetición, cambia también las siguientes.
    @discardableResult
    func save(_ edited: CalEvent, original: CalEvent?, future: Bool = false) -> Bool {
        let item = edited.ek ?? EKEvent(eventStore: ek)
        let name = edited.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item.title = name.isEmpty ? "Sin título" : name
        item.isAllDay = edited.allDay
        item.startDate = edited.start
        item.endDate = max(edited.end, edited.start)
        item.location = edited.place.isEmpty ? nil : edited.place
        item.notes = edited.notes.isEmpty ? nil : edited.notes
        if let chosen = calendars.first(where: { $0.calendarIdentifier == edited.tag }) {
            item.calendar = chosen
        } else if item.calendar == nil {
            item.calendar = ek.defaultCalendarForNewEvents
        }
        // La repetición y el aviso solo se tocan si se han cambiado, para no pisar reglas más finas.
        if original == nil || edited.repeatRule != original?.repeatRule || edited.repeatUntil != original?.repeatUntil {
            if let rule = edited.repeatRule {
                let end = edited.repeatUntil.map { EKRecurrenceEnd(end: $0) }
                item.recurrenceRules = [EKRecurrenceRule(recurrenceWith: Self.frequency(rule), interval: 1, end: end)]
            } else {
                item.recurrenceRules = nil
            }
        }
        if original == nil || edited.alert != original?.alert {
            item.alarms = edited.alert.map { [EKAlarm(relativeOffset: TimeInterval(-$0 * 60))] }
        }
        do {
            try ek.save(item, span: future ? .futureEvents : .thisEvent, commit: true)
            invalidate()
            return true
        } catch {
            errorMessage = "No se pudo guardar el evento: \(error.localizedDescription)"
            ek.reset()
            invalidate()
            return false
        }
    }

    func delete(_ event: CalEvent, future: Bool = false) {
        guard let item = event.ek else { return }
        do {
            try ek.remove(item, span: future ? .futureEvents : .thisEvent, commit: true)
        } catch {
            errorMessage = "No se pudo eliminar el evento: \(error.localizedDescription)"
            ek.reset()
        }
        invalidate()
    }

    /// Pega el evento copiado en ese día: mismo título, hora, duración y calendario, como evento suelto.
    func paste(on day: Date) {
        guard let source = copied else { return }
        let cal = Calendar.current
        let shift = cal.dateComponents([.day], from: cal.startOfDay(for: source.start), to: cal.startOfDay(for: day)).day ?? 0
        var e = source
        e.ek = nil
        e.start = cal.date(byAdding: .day, value: shift, to: source.start) ?? day
        e.end = cal.date(byAdding: .day, value: shift, to: source.end) ?? e.start
        e.repeatRule = nil
        e.repeatUntil = nil
        save(e, original: nil)
    }
}

// MARK: - Lo que pueden hacer los agentes (por MCP) en el calendario

extension CalendarStore {
    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func agentCheck() throws {
        guard hasAccess else {
            throw StoreError("AlvidiNote no tiene permiso para usar el calendario de este Mac. El usuario tiene que abrir «Calendario» dentro de AlvidiNote y darle acceso.")
        }
    }

    /// Busca un calendario por su nombre (o su id). Si no existe, el error dice cuáles hay.
    private func agentCalendar(_ raw: String, forWriting: Bool) throws -> EKCalendar {
        let q = Self.fold(raw)
        let all = calendars
        guard let found = all.first(where: { $0.calendarIdentifier == raw }) ?? all.first(where: { Self.fold($0.title) == q })
                ?? all.first(where: { Self.fold($0.title).contains(q) }) else {
            if forWriting { throw StoreError("No existe el calendario «\(raw)». En los que se puede escribir: \(agentWritable)") }
            var seen = Set<String>()
            throw StoreError("No existe el calendario «\(raw)». Los que hay: " + all.map(\.title).filter { seen.insert($0).inserted }.sorted().joined(separator: ", "))
        }
        if forWriting, !found.allowsContentModifications {
            throw StoreError("El calendario «\(found.title)» es de solo lectura. En los que se puede escribir: \(agentWritable)")
        }
        return found
    }

    /// El id que se da a los agentes: sin el prefijo de la cuenta, que es igual en todos y solo gasta.
    private func agentShortId(_ e: EKEvent) -> String {
        let full = e.eventIdentifier ?? "?"
        let short = full.split(separator: ":", maxSplits: 1).last.map(String.init) ?? full
        agentIds[short] = full
        return short
    }

    private func agentFind(_ id: String) -> EKEvent? {
        if let e = ek.event(withIdentifier: id) { return e }
        if let full = agentIds[id], let e = ek.event(withIdentifier: full) { return e }
        // Un id corto dado en otra sesión: se busca entre los eventos de alrededor.
        let cal = Calendar.current
        guard let from = cal.date(byAdding: .year, value: -1, to: Date()), let to = cal.date(byAdding: .year, value: 3, to: Date()) else { return nil }
        return ek.events(matching: ek.predicateForEvents(withStart: from, end: to, calendars: nil)).first { ($0.eventIdentifier ?? "").hasSuffix(":" + id) }
    }

    /// Los calendarios en los que se puede escribir, por nombre y sin repetidos.
    private var agentWritable: String {
        var seen = Set<String>()
        return calendars.filter(\.allowsContentModifications).map(\.title).filter { seen.insert($0).inserted }.sorted().joined(separator: ", ")
    }

    /// `times`: cuántas veces cae en las fechas pedidas un evento que se repite (se enseña una sola línea).
    private func agentLine(_ e: EKEvent, times: Int = 0) -> String {
        let start = e.startDate ?? Date(), end = e.endDate ?? start
        var when: String
        if e.isAllDay {
            when = AgentDate.day(start)
            if AgentDate.day(end) != when { when += " → " + AgentDate.day(end) }
            when += " (todo el día)"
        } else if AgentDate.day(start) == AgentDate.day(end) {
            when = AgentDate.day(start) + " " + AgentDate.time(start) + "–" + AgentDate.time(end)
        } else {
            when = AgentDate.day(start) + " " + AgentDate.time(start) + " → " + AgentDate.day(end) + " " + AgentDate.time(end)
        }
        var parts = [when, e.title ?? "Sin título", "[" + (e.calendar?.title ?? "?") + "]"]
        if let place = e.location, !place.isEmpty { parts.append("lugar: " + place) }
        if let notes = e.notes, !notes.isEmpty { parts.append("nota: " + String(notes.replacingOccurrences(of: "\n", with: " ").prefix(80))) }
        if let alarm = e.alarms?.first, alarm.absoluteDate == nil {
            let minutes = max(0, Int(-alarm.relativeOffset / 60))
            parts.append(minutes == 0 ? "aviso: a la hora" : "aviso: \(minutes) min antes")
        }
        if e.hasRecurrenceRules {
            let names: [EKRecurrenceFrequency: String] = [.daily: "cada día", .weekly: "cada semana", .monthly: "cada mes", .yearly: "cada año"]
            var text = "se repite " + (e.recurrenceRules?.first.flatMap { names[$0.frequency] } ?? "")
            if times > 1 { text += " (\(times) veces en estas fechas; esta es la primera)" }
            parts.append(text.trimmingCharacters(in: .whitespaces))
        }
        parts.append("id: " + agentShortId(e))
        return "- " + parts.joined(separator: " · ")
    }

    func agentCalendars() throws -> String {
        try agentCheck()
        let preferred = ek.defaultCalendarForNewEvents?.calendarIdentifier
        var lines: [String] = []
        for t in tags {
            var line = "- \(t.name) (cuenta: \(t.account))"
            if !t.editable { line += " — solo lectura" }
            if t.id == preferred { line += " — el de por defecto" }
            lines.append(line)
        }
        return lines.isEmpty ? "No hay calendarios en este Mac." : lines.joined(separator: "\n")
    }

    func agentEvents(_ a: [String: Any]) throws -> String {
        try agentCheck()
        let cal = Calendar.current
        var from = cal.startOfDay(for: Date())
        if let raw = a["from"] as? String, !raw.isEmpty {
            guard let p = AgentDate.parse(raw) else { throw StoreError("No entiendo la fecha «\(raw)». " + AgentDate.help) }
            from = p.date
        }
        let searching = !((a["text"] as? String) ?? "").isEmpty
        let noDates = ((a["from"] as? String) ?? "").isEmpty && ((a["to"] as? String) ?? "").isEmpty
        // Buscando algo por su nombre sin dar fechas, se mira desde hace un mes hasta dentro de dos años.
        if searching, noDates { from = cal.date(byAdding: .month, value: -1, to: from) ?? from }
        var to = cal.date(byAdding: searching && noDates ? .month : .day, value: searching && noDates ? 25 : 30, to: from) ?? from
        if let raw = a["to"] as? String, !raw.isEmpty {
            guard let p = AgentDate.parse(raw) else { throw StoreError("No entiendo la fecha «\(raw)». " + AgentDate.help) }
            // Un día sin hora cuenta entero.
            to = p.hasTime ? p.date : (cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: p.date)) ?? p.date)
        }
        guard to > from else { throw StoreError("«to» tiene que ser posterior a «from».") }
        if to.timeIntervalSince(from) > 3 * 366 * 86400 { throw StoreError("Como mucho se pueden pedir tres años de una vez.") }
        var only: [EKCalendar]?
        if let raw = a["calendar"] as? String, !raw.isEmpty { only = [try agentCalendar(raw, forWriting: false)] }
        var found = ek.events(matching: ek.predicateForEvents(withStart: from, end: to, calendars: only))
        // Los festivos y demás calendarios de solo lectura meten mucho ruido: solo salen si se piden.
        if only == nil, (a["all"] as? Bool) != true {
            found = found.filter { $0.calendar?.allowsContentModifications ?? true }
        }
        if let text = a["text"] as? String, !text.isEmpty {
            let q = Self.fold(text)
            found = found.filter { Self.fold(($0.title ?? "") + " " + ($0.location ?? "") + " " + ($0.notes ?? "")).contains(q) }
        }
        found.sort { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
        let limit = max(1, min(200, (a["limit"] as? NSNumber)?.intValue ?? 50))
        let range = "entre \(AgentDate.day(from)) y \(AgentDate.day(to.addingTimeInterval(-1)))"
        if found.isEmpty { return "No hay eventos \(range). Si esperabas alguno, prueba con otras fechas (`from` y `to`)." }
        // Un evento que se repite sale una sola vez (su primera vez en esas fechas), salvo que se pida cada una.
        var shown: [(event: EKEvent, times: Int)] = []
        if (a["expand"] as? Bool) == true {
            shown = found.map { ($0, 0) }
        } else {
            var index: [String: Int] = [:]
            for e in found {
                if e.hasRecurrenceRules, let id = e.eventIdentifier {
                    if let i = index[id] { shown[i].times += 1; continue }
                    index[id] = shown.count
                    shown.append((e, 1))
                } else {
                    shown.append((e, 0))
                }
            }
        }
        var lines = shown.prefix(limit).map { agentLine($0.event, times: $0.times) }
        if shown.count > limit { lines.append("… y \(shown.count - limit) más. Acota las fechas o sube `limit`.") }
        return "Eventos \(range):\n" + lines.joined(separator: "\n")
    }

    func agentSaveEvent(_ a: [String: Any]) throws -> String {
        try agentCheck()
        func str(_ k: String) -> String? { (a[k] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        func date(_ k: String) throws -> (date: Date, hasTime: Bool)? {
            guard let raw = str(k) else { return nil }
            guard let p = AgentDate.parse(raw) else { throw StoreError("No entiendo la fecha «\(raw)» de «\(k)». " + AgentDate.help) }
            return p
        }
        let cal = Calendar.current
        var existing: EKEvent?
        if let id = str("id") {
            guard let e = agentFind(id) else { throw StoreError("No hay ningún evento con ese id. Usa `calendar_events` para ver los eventos y sus ids.") }
            guard e.calendar?.allowsContentModifications ?? false else { throw StoreError("Ese evento está en un calendario de solo lectura.") }
            existing = e
        }
        let item = existing ?? EKEvent(eventStore: ek)
        let wasSeries = existing?.hasRecurrenceRules ?? false
        if let title = str("title") { item.title = title } else if existing == nil { throw StoreError("Falta el parámetro «title».") }

        let start = try date("start"), end = try date("end")
        if existing == nil, start == nil { throw StoreError("Falta el parámetro «start». " + AgentDate.help) }
        let wantsAllDay = a["all_day"] as? Bool
        if let start {
            var duration = existing.flatMap { e in e.startDate.flatMap { s in e.endDate?.timeIntervalSince(s) } }
            let wasAllDay = item.isAllDay
            let allDay = wantsAllDay ?? (existing != nil && end == nil ? item.isAllDay && !start.hasTime : !start.hasTime)
            // Si pasa de día entero a tener hora (o al revés), la duración de antes ya no vale.
            if existing != nil, wasAllDay != allDay { duration = nil }
            item.isAllDay = allDay
            item.startDate = allDay ? cal.startOfDay(for: start.date) : start.date
            if let end {
                item.endDate = allDay ? cal.startOfDay(for: end.date).addingTimeInterval(86399) : end.date
            } else if let duration {
                item.endDate = item.startDate.addingTimeInterval(duration)
            } else {
                item.endDate = item.startDate.addingTimeInterval(allDay ? 86399 : 3600)
            }
        } else {
            if let wantsAllDay { item.isAllDay = wantsAllDay }
            if let end { item.endDate = item.isAllDay ? cal.startOfDay(for: end.date).addingTimeInterval(86399) : end.date }
        }
        guard item.endDate >= item.startDate else { throw StoreError("El final («end») no puede ser anterior al principio («start»).") }

        var usedDefault = false
        if let name = str("calendar") {
            item.calendar = try agentCalendar(name, forWriting: true)
        } else if item.calendar == nil {
            usedDefault = true
            let preferred = ek.defaultCalendarForNewEvents
            guard let target = (preferred?.allowsContentModifications == true ? preferred : calendars.first { $0.allowsContentModifications }) else {
                throw StoreError("No hay ningún calendario en el que se pueda escribir.")
            }
            item.calendar = target
        }
        if a["place"] != nil { item.location = str("place") }
        if a["notes"] != nil { item.notes = str("notes") }
        if let minutes = (a["alert_minutes"] as? NSNumber)?.intValue ?? Int(a["alert_minutes"] as? String ?? "") {
            item.alarms = minutes < 0 ? nil : [EKAlarm(relativeOffset: TimeInterval(-minutes * 60))]
        }
        if let rule = str("repeat")?.lowercased() {
            let frequencies: [String: EKRecurrenceFrequency] = [
                "dia": .daily, "día": .daily, "diario": .daily, "daily": .daily, "semana": .weekly, "semanal": .weekly, "weekly": .weekly,
                "mes": .monthly, "mensual": .monthly, "monthly": .monthly, "año": .yearly, "anual": .yearly, "yearly": .yearly]
            if ["no", "nunca", "none", "never"].contains(rule) {
                item.recurrenceRules = nil
            } else if let frequency = frequencies[rule] {
                item.recurrenceRules = [EKRecurrenceRule(recurrenceWith: frequency, interval: 1, end: nil)]
            } else {
                throw StoreError("No entiendo la repetición «\(rule)». Valen: dia, semana, mes, año o no.")
            }
        }
        do {
            // Un cambio en un evento que se repite (también quitarle la repetición) vale para toda la serie.
            try ek.save(item, span: (wasSeries || item.hasRecurrenceRules) && existing != nil ? .futureEvents : .thisEvent, commit: true)
        } catch {
            ek.reset()
            invalidate()
            throw StoreError("El calendario no ha dejado guardar el evento: \(error.localizedDescription)")
        }
        invalidate()
        var reply = (existing == nil ? "Evento creado" : "Evento actualizado") + ":\n" + agentLine(item)
        if existing != nil, wasSeries || item.hasRecurrenceRules { reply += "\nEl cambio vale para toda la serie." }
        if usedDefault {
            reply += "\nNo has dicho calendario y ha ido al de por defecto («\(item.calendar?.title ?? "?")»). Si por el tema encaja mejor otro (\(agentWritable)), cámbialo ahora: calendar_save_event con este id y `calendar`."
        }
        return reply
    }

    func agentDeleteEvent(_ a: [String: Any]) throws -> String {
        try agentCheck()
        guard let id = a["id"] as? String, let item = agentFind(id) else {
            throw StoreError("No hay ningún evento con ese id. Usa `calendar_events` para ver los eventos y sus ids.")
        }
        let line = agentLine(item)
        if item.hasRecurrenceRules, (a["series"] as? Bool) != true {
            throw StoreError("Este evento se repite, y eliminarlo quita TODAS sus repeticiones:\n\(line)\nNo se ha eliminado nada. Si el usuario quiere quitar la serie entera, repite la llamada con series=true.")
        }
        do {
            try ek.remove(item, span: item.hasRecurrenceRules ? .futureEvents : .thisEvent, commit: true)
        } catch {
            ek.reset()
            invalidate()
            throw StoreError("El calendario no ha dejado eliminar el evento: \(error.localizedDescription)")
        }
        invalidate()
        return (item.hasRecurrenceRules ? "Serie eliminada entera:\n" : "Evento eliminado:\n") + line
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
    @State private var pendingMove: PendingMove?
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
        Group {
            if store.hasAccess { content } else { CalendarAccessView() }
        }
            .onAppear {
                // Deslizar con dos dedos pasa de semana en semana o, en la vista de mes, de mes en mes
                // (un gesto, un mes: la inercia no cuenta).
                wheel.oneStepPerGesture = { mode == .month }
                wheel.start { delta in
                    guard overGrid, draft == nil, !showTags else { return false }
                    if delta != 0 { step(delta) }
                    return true
                }
            }
            .onDisappear { wheel.stop() }
            .onChange(of: store.jump, initial: true) { _, day in
                guard let day else { return }
                selected = cal.startOfDay(for: day)
                week = Self.weekIndex(of: day)
                topWeek = Self.weekOfMonthStart(for: day)
                store.jump = nil
            }
            .navigationTitle("Calendario")
            .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
            .confirmationDialog("Este evento se repite", isPresented: Binding(get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } }), titleVisibility: .visible) {
                Button("Mover solo este") { if let m = pendingMove { store.save(m.moved, original: m.original) }; pendingMove = nil }
                Button("Mover este y los siguientes") { if let m = pendingMove { store.save(m.moved, original: m.original, future: true) }; pendingMove = nil }
                Button("Cancelar", role: .cancel) { pendingMove = nil }
            } message: {
                Text("¿Lo cambio de día solo esta vez o también en las repeticiones que vienen después?")
            }
            .alert("No se ha podido", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
                Button("Vale", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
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
            topWeek = Self.weekOfMonthStart(for: target)
        } else {
            week += delta
        }
    }

    private func goToday() {
        selected = cal.startOfDay(for: Date())
        week = 0
        topWeek = Self.weekOfMonthStart(for: Date())
    }

    private func create(on day: Date) {
        draft = EventDraft(event: store.newEvent(on: day), isNew: true)
    }

    /// Lleva un evento arrastrado a otro día, a la misma hora y con la misma duración.
    private func move(_ event: CalEvent, to day: Date) {
        let from = cal.startOfDay(for: event.shownOn ?? event.start)
        let shift = cal.dateComponents([.day], from: from, to: cal.startOfDay(for: day)).day ?? 0
        guard shift != 0 else { Journal.log("Calendario: arrastra «\(event.title)» y lo suelta en su mismo día"); return }
        Journal.log("Calendario: arrastra «\(event.title)» \(shift) días" + ((store.tag(event.tag)?.editable ?? true) ? "" : " — rechazado: calendario de solo lectura"))
        guard store.tag(event.tag)?.editable ?? true else {
            store.errorMessage = "Ese evento es de un calendario de solo lectura y no se puede mover."
            return
        }
        var moved = event
        moved.start = cal.date(byAdding: .day, value: shift, to: event.start) ?? event.start
        moved.end = cal.date(byAdding: .day, value: shift, to: event.end) ?? event.end
        selected = cal.startOfDay(for: day)
        if event.isSeries {
            // Si se repite, hay que preguntar a cuáles afecta.
            pendingMove = PendingMove(original: event, moved: moved)
        } else {
            store.save(moved, original: event)
        }
    }

    // MARK: Vista

    private var header: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 26, weight: .bold))
            Spacer()
            Button { showTags.toggle() } label: { Label("Calendarios", systemImage: "checklist") }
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
        let _ = store.revision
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
                        topWeek = Self.weekOfMonthStart(for: day)
                    }
                    .padding(14)
                    Divider()
                    DayPanel(day: selected, events: store.events(on: selected),
                             onOpen: { if !store.openLinked($0) { draft = EventDraft(event: $0, isNew: false) } },
                             onNew: { create(on: selected) })
                }
                .frame(width: 270)
            }
        }
    }

    /// Vista de mes: seis semanas fijas. Se cambia de mes con las flechas de arriba; no se desliza.
    /// Las casillas que sobran son del mes de al lado y, al pulsarlas, llevan a ese mes.
    private func monthScroll(_ today: Date, _ total: CGFloat) -> some View {
        let height = max(60, total / 6)
        let month = shownMonth
        let first = topWeek ?? 0
        return VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { offset in
                weekRow(first + offset, today, height: height, month: month)
            }
        }
        .onAppear { store.prefetch(around: month, months: 2) }
        .onChange(of: month) { store.prefetch(around: month, months: 2) }
    }

    private func weekRow(_ index: Int, _ today: Date, height: CGFloat, month: Date?) -> some View {
        let perLine: CGFloat = mode == .month ? 19 : 34
        return WeekRow(days: days(ofWeek: index), today: today, selected: selected, month: month,
                       lines: max(1, Int((height - 36) / perLine)), detailed: mode == .week,
                       height: height, revision: store.revision, hidden: store.hiddenTags, canPaste: store.copied != nil,
                       onSelect: { day in
                           selected = day
                           if mode == .month, !cal.isDate(day, equalTo: shownMonth, toGranularity: .month) {
                               topWeek = Self.weekOfMonthStart(for: day)
                           }
                       },
                       onCreate: { selected = $0; create(on: $0) },
                       onOpen: { if !store.openLinked($0) { draft = EventDraft(event: $0, isNew: false) } },
                       onMove: { event, day in move(event, to: day) },
                       onPaste: { selected = $0; store.paste(on: $0) })
            .equatable()
    }
}

/// Una semana del calendario. Solo se repinta si cambia algo de lo que enseña:
/// así deslizar el mes va fluido aunque haya muchas semanas.
private struct WeekRow: View, Equatable {
    let days: [Date]
    let today: Date
    let selected: Date
    let month: Date?
    let lines: Int
    let detailed: Bool
    let height: CGFloat
    let revision: Int
    let hidden: Set<String>
    let canPaste: Bool
    let onSelect: (Date) -> Void
    let onCreate: (Date) -> Void
    let onOpen: (CalEvent) -> Void
    let onMove: (CalEvent, Date) -> Void
    let onPaste: (Date) -> Void
    @EnvironmentObject var store: CalendarStore

    static func == (a: WeekRow, b: WeekRow) -> Bool {
        let cal = Calendar.current
        func monthKey(_ d: Date?) -> Int { d.map { cal.component(.year, from: $0) * 12 + cal.component(.month, from: $0) } ?? 0 }
        // La selección solo importa si cae (o caía) en esta semana.
        let touched = a.days.contains(a.selected) || b.days.contains(b.selected)
        return a.days == b.days && a.today == b.today && (!touched || a.selected == b.selected)
            && monthKey(a.month) == monthKey(b.month) && a.lines == b.lines && a.detailed == b.detailed
            && a.height == b.height && a.revision == b.revision && a.hidden == b.hidden && a.canPaste == b.canPaste
    }

    var body: some View {
        let cal = Calendar.current
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                DayCell(day: day,
                        dimmed: month.map { !cal.isDate(day, equalTo: $0, toGranularity: .month) } ?? false,
                        isToday: day == today, isSelected: day == selected,
                        events: store.events(on: day), lines: lines, detailed: detailed,
                        onOpen: onOpen, onMove: onMove)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(day) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { onCreate(day) })
                    .contextMenu {
                        Button { onCreate(day) } label: { Label("Nuevo evento", systemImage: "plus") }
                        Button { onPaste(day) } label: { Label("Pegar", systemImage: "doc.on.clipboard") }
                            .disabled(!canPaste)
                    }
            }
        }
        .frame(height: height)
    }
}

/// Un evento que se repite, a medio mover: falta saber a cuáles afecta.
struct PendingMove {
    let original: CalEvent
    let moved: CalEvent
}

/// Escucha la rueda del ratón o el trackpad y avisa cada vez que se ha «pasado» una semana.
final class WheelMonitor {
    private var monitor: Any?
    private var acc: CGFloat = 0
    private var fired = false
    private var lastNotch = Date.distantPast
    /// Cuando devuelve cierto, cada gesto cuenta como un solo paso, por largo que sea.
    var oneStepPerGesture: () -> Bool = { false }

    /// `handler` recibe +1 (hacia delante) o -1 (hacia atrás) y devuelve si se ha hecho cargo.
    func start(_ handler: @escaping (Int) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            // Si no estamos sobre el calendario, el evento sigue su camino.
            if !handler(0) { self.acc = 0; self.fired = false; return event }
            let precise = event.hasPreciseScrollingDeltas
            let dy = event.scrollingDeltaY * (precise ? 1 : 60)
            if self.oneStepPerGesture() {
                if precise {
                    // Trackpad o Magic Mouse: un gesto, un paso. Lo que sigue por inercia se descarta.
                    if event.phase == .began || event.phase == .mayBegin { self.acc = 0; self.fired = false }
                    if event.momentumPhase.isEmpty, !self.fired {
                        self.acc += dy
                        if abs(self.acc) >= 36 {
                            self.fired = true
                            _ = handler(self.acc > 0 ? -1 : 1)
                        }
                    }
                    if event.phase == .ended || event.phase == .cancelled { self.acc = 0 }
                } else if dy != 0, Date().timeIntervalSince(self.lastNotch) > 0.18 {
                    // Rueda de ratón: un paso por muesca, sin encadenar varios de golpe.
                    self.lastNotch = Date()
                    _ = handler(dy > 0 ? -1 : 1)
                }
                return nil
            }
            guard dy != 0 else { return event }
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
    /// Se soltó un evento arrastrado sobre este día.
    var onMove: (CalEvent, Date) -> Void = { _, _ in }
    @EnvironmentObject var store: CalendarStore
    @State private var targeted = false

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
                chip(event)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen(event) }
                    // Arrastrar a otro día: conserva la hora y la duración.
                    .onDrag {
                        // Las fechas que vienen de una base de datos se cambian en su página, no arrastrando.
                        store.dragging = event.page == nil ? event : nil
                        return NSItemProvider(object: event.id as NSString)
                    } preview: {
                        chip(event).frame(width: 150).padding(4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor)))
                    }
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
        .background(targeted ? Theme.green.opacity(0.28) : (isSelected ? Theme.green.opacity(0.14) : (dimmed ? Color.black.opacity(0.12) : Color.primary.opacity(0.03))))
        .overlay(Rectangle().stroke(targeted || isSelected ? Theme.green.opacity(0.8) : Color.primary.opacity(0.14), lineWidth: targeted || isSelected ? 1.5 : 0.5))
        .onDrop(of: [UTType.plainText, UTType.text], isTargeted: $targeted) { _ in
            guard let event = store.dragging else {
                Journal.log("Calendario: se suelta algo en un día pero no hay evento arrastrable (una fecha de una base de datos se cambia en su página)")
                return false
            }
            store.dragging = nil
            onMove(event, day)
            return true
        }
    }

    /// La pastilla de un evento dentro de la casilla.
    private func chip(_ event: CalEvent) -> some View {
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
                    .background(Capsule().fill(tag.color.opacity(0.25)))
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
        let _ = store.revision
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
        let editable = store.tag(event.tag)?.editable ?? true
        content.contextMenu {
            if event.page != nil {
                Button { onEdit() } label: { Label("Abrir la página", systemImage: "doc.text") }
            } else {
                Button { onEdit() } label: { Label(editable ? "Editar" : "Ver", systemImage: "pencil") }
                Button { store.copied = event } label: { Label("Copiar", systemImage: "doc.on.doc") }
            }
            if editable, event.page == nil {
                Divider()
                if event.isSeries {
                    Button(role: .destructive) { store.delete(event) } label: { Label("Eliminar solo este", systemImage: "trash") }
                    Button(role: .destructive) { store.delete(event, future: true) } label: { Label("Eliminar este y los siguientes", systemImage: "trash.slash") }
                } else {
                    Button(role: .destructive) { store.delete(event) } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
        }
    }
}

private extension View {
    func eventMenu(_ event: CalEvent, onEdit: @escaping () -> Void) -> some View {
        modifier(EventMenu(event: event, onEdit: onEdit))
    }
}

// MARK: - Calendarios (hacen de etiquetas)

/// Los calendarios de cada cuenta, con una casilla para mostrarlos u ocultarlos.
private struct TagManager: View {
    @EnvironmentObject var store: CalendarStore
    @State private var newName = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Calendarios").font(.headline)
            if store.tags.isEmpty {
                Text("Este Mac todavía no tiene ningún calendario.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(store.accounts, id: \.title) { account in
                VStack(alignment: .leading, spacing: 5) {
                    Text(account.title).font(.caption).foregroundStyle(.secondary)
                    ForEach(account.tags) { tag in
                        Toggle(isOn: Binding(
                            get: { !store.hiddenTags.contains(tag.id) },
                            set: { if $0 { store.hiddenTags.remove(tag.id) } else { store.hiddenTags.insert(tag.id) } })) {
                            HStack(spacing: 6) {
                                Circle().fill(tag.color).frame(width: 10, height: 10)
                                Text(tag.name).lineLimit(1)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Divider()
            HStack {
                TextField("Nuevo calendario", text: $newName).onSubmit { add() }
                Button("Crear") { add() }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Abrir Google Calendar") { if let url = URL(string: "https://calendar.google.com/calendar/u/0/r/settings/createcalendar") { NSWorkspace.shared.open(url) } }
                    .buttonStyle(.borderless)
            }
            Button("Añadir una cuenta en este Mac…") { CalendarStore.openInternetAccounts() }.buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func add() {
        if let error = store.createCalendar(named: newName) { message = error } else { message = ""; newName = "" }
    }
}

/// Antes de tener permiso: qué hace falta y cómo darlo.
private struct CalendarAccessView: View {
    @EnvironmentObject var store: CalendarStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Calendario").font(.system(size: 34, weight: .bold)).padding(.top, 48)
                Text("AlvidiNote usa los calendarios que ya tiene tu Mac: tus cuentas de Google, iCloud u Outlook. Lo que escribas aquí va a esas cuentas y de ahí a tu iPhone, con sus avisos.")
                    .foregroundStyle(.secondary)
                if store.wasDenied {
                    Text("El permiso está desactivado. Actívalo en Ajustes del Sistema › Privacidad y seguridad › Calendarios, en «AlvidiNote», con acceso completo.")
                    Button("Abrir Ajustes del Sistema") { CalendarStore.openPrivacySettings() }
                        .buttonStyle(.borderedProminent).tint(Theme.green).controlSize(.large)
                } else {
                    Button("Dar acceso a los calendarios") { store.requestAccess() }
                        .buttonStyle(.borderedProminent).tint(Theme.green).controlSize(.large)
                }
                Button("Añadir una cuenta en este Mac…") { CalendarStore.openInternetAccounts() }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(.horizontal, 48)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Crear y editar eventos

struct EventDraft: Identifiable {
    let id = UUID()
    var event: CalEvent
    let isNew: Bool
    /// Cómo estaba al abrirlo, para saber qué se cambió.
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

    /// Es una repetición de una serie: hay que preguntar si el cambio es para una o para las siguientes también.
    private var isOccurrence: Bool { !draft.isNew && draft.original.isSeries }
    /// Los calendarios suscritos o de solo lectura no se pueden cambiar.
    private var editable: Bool { draft.isNew || (store.tag(draft.original.tag)?.editable ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Título del evento", text: $draft.event.title)
                .textFieldStyle(.plain).font(.title2.weight(.semibold))
            Divider()
            Form {
                Toggle("Todo el día", isOn: $draft.event.allDay)
                DatePicker("Empieza", selection: $draft.event.start, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                DatePicker("Termina", selection: $draft.event.end, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                Picker("Calendario", selection: $draft.event.tag) {
                    ForEach(store.accounts, id: \.title) { account in
                        Section(account.title) {
                            ForEach(account.tags.filter { $0.editable || $0.id == draft.event.tag }) { t in
                                Text(t.name).tag(String?.some(t.id))
                            }
                        }
                    }
                }
                Picker("Aviso", selection: $draft.event.alert) {
                    Text("Sin aviso").tag(Int?.none)
                    Text("A la hora").tag(Int?.some(0))
                    Text("5 minutos antes").tag(Int?.some(5))
                    Text("10 minutos antes").tag(Int?.some(10))
                    Text("15 minutos antes").tag(Int?.some(15))
                    Text("30 minutos antes").tag(Int?.some(30))
                    Text("1 hora antes").tag(Int?.some(60))
                    Text("1 día antes").tag(Int?.some(1440))
                    if let other = draft.original.alert, ![0, 5, 10, 15, 30, 60, 1440].contains(other) {
                        Text("\(other) minutos antes").tag(Int?.some(other))
                    }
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
            .disabled(!editable)
            if !editable {
                Text("Este calendario es de solo lectura: el evento no se puede cambiar desde aquí.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if !draft.isNew && editable {
                    Button("Eliminar", role: .destructive) {
                        if isOccurrence { askDeleteScope = true } else { confirmDelete = true }
                    }
                }
                Spacer()
                Button(editable ? "Cancelar" : "Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
                if editable {
                    Button("Guardar") {
                        if isOccurrence { askSaveScope = true } else { save(future: false) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: draft.event.start) { old, new in
            // Al mover el inicio, el final se mueve con él para conservar la duración.
            draft.event.end = new.addingTimeInterval(max(0, draft.event.end.timeIntervalSince(old)))
        }
        .confirmationDialog("¿Eliminar «\(draft.event.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar el evento", role: .destructive) { store.delete(draft.original); dismiss() }
        } message: {
            Text("Se borra también de tu cuenta (Google, iCloud…) y del iPhone.")
        }
        .confirmationDialog("Este evento se repite", isPresented: $askSaveScope, titleVisibility: .visible) {
            Button("Solo este evento") { save(future: false) }
            Button("Este y los siguientes") { save(future: true) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("¿El cambio es solo para este día o también para las repeticiones que vienen después?")
        }
        .confirmationDialog("Este evento se repite", isPresented: $askDeleteScope, titleVisibility: .visible) {
            Button("Eliminar solo este", role: .destructive) { store.delete(draft.original); dismiss() }
            Button("Eliminar este y los siguientes", role: .destructive) { store.delete(draft.original, future: true); dismiss() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func save(future: Bool) {
        if store.save(draft.event, original: draft.isNew ? nil : draft.original, future: future) { dismiss() }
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
        let _ = Perf.hit("Hoy")
        let _ = store.revision
        let today = Calendar.current.startOfDay(for: Date())
        let events = store.events(on: day)
        if !store.hasAccess {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hoy").font(.headline).foregroundStyle(.secondary)
                    Text("Para ver aquí tus eventos, AlvidiNote necesita permiso para usar los calendarios de este Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if store.wasDenied {
                    Button("Abrir Ajustes del Sistema") { CalendarStore.openPrivacySettings() }
                } else {
                    Button("Dar acceso") { store.requestAccess() }.buttonStyle(.borderedProminent).tint(Theme.green)
                }
            }
        } else {
        // Con sitio, la lista y el mes van lado a lado; en una ventana estrecha, el mes baja debajo.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                column(events, today).frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
                mini
            }
            VStack(alignment: .leading, spacing: 14) {
                column(events, today).frame(maxWidth: .infinity, alignment: .leading)
                mini
            }
        }
        .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
        }
    }

    private var mini: some View {
        MiniMonth(selected: day) { day = $0 }
            .frame(width: 230)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
    }

    private func column(_ events: [CalEvent], _ today: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if day == today { Text("Hoy").font(.headline).foregroundStyle(.secondary).fixedSize() }
                Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(day == today ? .callout : .headline)
                    .foregroundStyle(day == today ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Añadir") { draft = EventDraft(event: store.newEvent(on: day), isNew: true) }.buttonStyle(.borderless).fixedSize()
                Button("Ver calendario") { model.route = .calendar }.buttonStyle(.borderless).fixedSize()
            }
            if events.isEmpty {
                Text(day == today ? "No tienes nada hoy." : "Nada este día.").foregroundStyle(.tertiary).padding(.vertical, 4)
            }
            ForEach(events) { event in
                Button { if !store.openLinked(event) { draft = EventDraft(event: event, isNew: false) } } label: { EventRow(event: event) }.buttonStyle(.plain)
                    .eventMenu(event, onEdit: { if !store.openLinked(event) { draft = EventDraft(event: event, isNew: false) } })
            }
        }
    }
}
