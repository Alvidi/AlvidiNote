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
    /// El evento copiado (botón derecho o ⌘C), listo para pegar en otro día.
    @Published var copied: [CalEvent] = []
    /// El evento señalado con un clic. Un doble clic lo abre; ⌘C lo copia.
    /// Los eventos señalados con un clic (con Mayúsculas o ⌘ se van sumando). Un doble clic abre; ⌘C copia.
    @Published var picked: [CalEvent] = []
    /// Cuándo se pulsó un evento por última vez: el mismo clic llega también al día de debajo, y ese ni debe
    /// quitar la señal ni (si es doble) crear un evento nuevo.
    private(set) var eventTapAt = Date.distantPast
    /// Pide confirmación para eliminar lo señalado.
    @Published var askDelete = false

    func isPicked(_ event: CalEvent) -> Bool { picked.contains { $0.id == event.id } }
    var justTappedEvent: Bool { Date().timeIntervalSince(eventTapAt) < 0.45 }
    func touched() { eventTapAt = Date() }

    /// Un clic en un evento: lo señala. Con Mayúsculas o ⌘ lo suma a los señalados (o lo quita si ya lo estaba).
    func tap(_ event: CalEvent) {
        eventTapAt = Date()
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) || flags.contains(.command) {
            if let i = picked.firstIndex(where: { $0.id == event.id }) { picked.remove(at: i) } else { picked.append(event) }
        } else if picked.count != 1 || picked.first?.id != event.id {
            picked = [event]
        }
    }

    /// Copia ese evento; si forma parte de varios señalados, los copia todos.
    func copy(_ event: CalEvent? = nil) {
        let list = event.map { e in isPicked(e) && picked.count > 1 ? picked : [e] } ?? picked
        copied = list.filter { $0.page == nil }
        Journal.log("Calendario: copia \(copied.count) evento(s)")
    }

    /// Elimina lo señalado (de los que se repiten, solo ese día). Los de solo lectura se dejan.
    func deletePicked() {
        let list = picked.filter { $0.page == nil && (tag($0.tag)?.editable ?? true) }
        Journal.log("Calendario: elimina \(list.count) evento(s) señalados")
        for e in list { delete(e) }
        picked = []
    }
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
        tagCache = nil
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
        tagCache = nil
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
        guard !prefetching, !prefetchQueue.isEmpty else { return }
        prefetching = true
        // Se espera a que la pantalla esté pintada: leer meses justo al abrir se nota como un tirón.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            self?.prefetchNext()
        }
    }

    private func prefetchNext() {
        while let next = prefetchQueue.first, cache[Self.monthKey(next)] != nil { prefetchQueue.removeFirst() }
        guard let next = prefetchQueue.first else { prefetching = false; return }
        prefetchQueue.removeFirst()
        cache[Self.monthKey(next)] = loadMonth(containing: next)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 70_000_000)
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

    /// Los calendarios ya leídos. Cada evento pintado los consulta, así que no se le piden al sistema cada vez:
    /// solo cuando algo cambia (ver `invalidate` y `setLinked`).
    private var tagCache: [CalTag]?
    private var tagIndex: [String: CalTag] = [:]

    var tags: [CalTag] {
        if let tagCache { return tagCache }
        let fresh = calendars.map { c in
            CalTag(id: c.calendarIdentifier, name: c.title, color: Color(nsColor: c.color ?? .systemGray),
                   account: c.source?.title ?? "Otros", editable: c.allowsContentModifications)
        }
        .sorted { ($0.account, $0.name) < ($1.account, $1.name) } + linkedTags
        tagCache = fresh
        tagIndex = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return fresh
    }

    /// Los calendarios agrupados por cuenta (cada cuenta de Google es una).
    var accounts: [(title: String, tags: [CalTag])] {
        Dictionary(grouping: tags, by: \.account).map { (title: $0.key, tags: $0.value) }.sorted { $0.title < $1.title }
    }

    func tag(_ id: String?) -> CalTag? {
        guard let id else { return nil }
        _ = tags
        return tagIndex[id]
    }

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
        Journal.log("Calendario: elimina «\(event.title)»" + (future ? " y los siguientes" : ""))
        do {
            try ek.remove(item, span: future ? .futureEvents : .thisEvent, commit: true)
        } catch {
            errorMessage = "No se pudo eliminar el evento: \(error.localizedDescription)"
            ek.reset()
        }
        invalidate()
    }

    /// Los días que ocupa un evento, tal como se ven en la rejilla.
    func daysCovered(by event: CalEvent) -> [Date] {
        let cal = Calendar.current
        var out: [Date] = []
        var day = cal.startOfDay(for: event.start)
        while day <= event.end, out.count < 370 {
            if !(day == event.end && day > event.start) { out.append(day) }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out.isEmpty ? [cal.startOfDay(for: event.start)] : out
    }

    /// Parte un evento de varios días en eventos sueltos, uno por día, independientes entre sí: quitar uno deja
    /// los demás. Vale tanto para uno que ya existe (se sustituye) como para uno que se está creando.
    @discardableResult
    func split(_ event: CalEvent) -> Bool {
        let cal = Calendar.current
        let days = daysCovered(by: event)
        guard days.count > 1 else { return save(event, original: nil) }
        let startParts = cal.dateComponents([.hour, .minute], from: event.start)
        let endParts = cal.dateComponents([.hour, .minute], from: event.end)
        let startMinutes = (startParts.hour ?? 0) * 60 + (startParts.minute ?? 0)
        let endMinutes = (endParts.hour ?? 0) * 60 + (endParts.minute ?? 0)
        // Con hora: cada día va de la hora de inicio a la de fin. Si eso no tiene sentido, cada día es entero.
        let timed = !event.allDay && endMinutes > startMinutes
        var made = 0
        for day in days {
            var piece = CalEvent(start: day, end: day)
            piece.title = event.title
            piece.place = event.place
            piece.notes = event.notes
            piece.alert = event.alert
            piece.tag = event.tag
            if timed {
                piece.start = cal.date(byAdding: .minute, value: startMinutes, to: day) ?? day
                piece.end = cal.date(byAdding: .minute, value: endMinutes, to: day) ?? piece.start
            } else {
                piece.allDay = true
                piece.end = (cal.date(byAdding: .day, value: 1, to: day) ?? day).addingTimeInterval(-1)
            }
            if save(piece, original: nil) { made += 1 }
        }
        Journal.log("Calendario: parte «\(event.title)» en \(made) de \(days.count) días sueltos")
        guard made == days.count else { return false }
        // Solo cuando están todos los trozos se quita el evento largo.
        if event.ek != nil { delete(event) }
        picked = []
        return true
    }

    /// Pega lo copiado a partir de ese día. Cada copia es un evento nuevo e independiente del original: mismo
    /// título, hora, duración, lugar, notas y aviso, sin repetición. Si se copiaron varios, conservan los días
    /// que había entre ellos.
    func paste(on day: Date) {
        guard !copied.isEmpty else { return }
        let cal = Calendar.current
        let target = cal.startOfDay(for: day)
        guard let base = copied.map({ cal.startOfDay(for: $0.start) }).min() else { return }
        let shift = cal.dateComponents([.day], from: base, to: target).day ?? 0
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        var made = 0
        for source in copied {
            var e = CalEvent(start: source.start, end: source.end)
            e.title = source.title
            e.allDay = source.allDay
            e.place = source.place
            e.notes = source.notes
            e.alert = source.alert
            // Si el original es de un calendario de solo lectura (festivos, suscripciones), la copia va al de siempre.
            e.tag = (tag(source.tag)?.editable ?? false) ? source.tag : nil
            if source.allDay {
                // Días enteros, contados como se ven: un evento de un día se pega como un día, nunca como dos.
                let first = cal.startOfDay(for: source.start)
                var last = cal.startOfDay(for: source.end)
                if last > first, source.end == last { last = cal.date(byAdding: .day, value: -1, to: last) ?? last }
                let span = max(0, cal.dateComponents([.day], from: first, to: last).day ?? 0)
                let start = cal.date(byAdding: .day, value: shift, to: first) ?? target
                e.start = start
                e.end = (cal.date(byAdding: .day, value: span + 1, to: start) ?? start).addingTimeInterval(-1)
            } else {
                e.start = cal.date(byAdding: .day, value: shift, to: source.start) ?? day
                e.end = cal.date(byAdding: .day, value: shift, to: source.end) ?? e.start
            }
            let ok = save(e, original: nil)
            if ok { made += 1 }
            Journal.log("Calendario: pega «\(e.title)» del \(stamp.string(from: e.start)) al \(stamp.string(from: e.end))" + (ok ? "" : " — no se pudo guardar"))
        }
        if made > 0 { picked = [] }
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

enum Fecha {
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
