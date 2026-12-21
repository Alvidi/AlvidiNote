import Foundation

// Orden y filtros guardados de una base de datos, como las vistas de Notion. Van en la cabecera de la base, dentro de
// "view", en JSON que se entiende a simple vista (y que entiende cualquier asistente):
//
//   "sort":   {"prop": "fecha", "dir": "desc"}
//   "filter": [{"prop": "estado", "op": "is", "values": ["Hecho", "En curso"]},
//              {"prop": "precio", "op": ">", "value": "10"},
//              {"prop": "fecha", "op": "onOrAfter", "value": "today"}]
//
// "prop" es el id de la propiedad (el de "schema"). Una fila sale si cumple todos los filtros. Un filtro a medias (sin el
// valor que necesita) no quita nada, como en Notion. Las versiones anteriores guardaban "filters": {"estado": "Hecho"}:
// se sigue leyendo, y al cambiar algo se pasa a la forma nueva.

/// El orden guardado de una base: por qué propiedad y en qué sentido. "asc": de la A a la Z, de menor a mayor, de más
/// antigua a más reciente o en el orden de las opciones; "desc": al revés. Las filas sin valor van siempre al final.
struct DbSort: Codable, Hashable {
    var prop: String
    var dir: String?
    var descending: Bool { dir == "desc" }
    init(prop: String, descending: Bool) {
        self.prop = prop
        dir = descending ? "desc" : "asc"
    }
}

/// Un filtro guardado de una base: una propiedad, cómo se compara (`FilterOp`) y con qué.
struct DbFilter: Codable, Hashable {
    var prop: String
    var op: String
    /// Texto, número o fecha (AAAA-MM-DD, o "today" para el día de hoy).
    var value: String?
    /// Opciones de una selección o de unas etiquetas: vale cualquiera de ellas.
    var values: [String]?
}

/// Las comparaciones que sabe hacer un filtro. El nombre es lo que se guarda en "op".
enum FilterOp: String, CaseIterable {
    case contains, notContains
    case `is`, isNot
    case equal = "=", notEqual = "!=", greater = ">", less = "<", greaterOrEqual = ">=", lessOrEqual = "<="
    case before, after, onOrBefore, onOrAfter, thisWeek, thisMonth
    case checked, unchecked
    case empty, notEmpty

    /// Las que se ofrecen para cada tipo de propiedad, en el orden del menú.
    static func offered(for type: PropType) -> [FilterOp] {
        switch type {
        case .title, .text, .url: return [.contains, .notContains, .empty, .notEmpty]
        case .number: return [.equal, .notEqual, .greater, .less, .greaterOrEqual, .lessOrEqual, .empty, .notEmpty]
        case .select, .multiSelect: return [.is, .isNot, .empty, .notEmpty]
        case .date: return [.is, .before, .after, .onOrBefore, .onOrAfter, .thisWeek, .thisMonth, .empty, .notEmpty]
        case .checkbox: return [.checked, .unchecked]
        }
    }

    /// Cómo se dice en la app: «Precio > 10», «Nombre contiene casa», «Fecha desde hoy».
    func label(for type: PropType) -> String {
        switch self {
        case .contains: return "contiene"
        case .notContains: return "no contiene"
        case .is: return type == .multiSelect ? "tiene" : "es"
        case .isNot: return type == .multiSelect ? "no tiene" : "no es"
        case .equal: return "="
        case .notEqual: return "≠"
        case .greater: return ">"
        case .less: return "<"
        case .greaterOrEqual: return "≥"
        case .lessOrEqual: return "≤"
        case .before: return "antes de"
        case .after: return "después de"
        case .onOrBefore: return "hasta"
        case .onOrAfter: return "desde"
        case .thisWeek: return "esta semana"
        case .thisMonth: return "este mes"
        case .checked: return "marcada"
        case .unchecked: return "sin marcar"
        case .empty: return "vacío"
        case .notEmpty: return "no vacío"
        }
    }

    /// Qué hay que darle al filtro además de la comparación.
    func input(for type: PropType) -> FilterInput {
        switch self {
        case .empty, .notEmpty, .checked, .unchecked, .thisWeek, .thisMonth: return .none
        case .contains, .notContains: return .text
        case .equal, .notEqual, .greater, .less, .greaterOrEqual, .lessOrEqual: return .number
        case .before, .after, .onOrBefore, .onOrAfter: return .day
        case .is, .isNot:
            switch type {
            case .select, .multiSelect: return .options
            case .date: return .day
            case .number: return .number
            default: return .text
            }
        }
    }
}

enum FilterInput { case none, text, number, day, options }

enum DbRules {
    // MARK: Lo guardado

    /// Los filtros de una vista: los nuevos, o los de antes ("filters") pasados a la forma nueva.
    static func filters(_ view: DbView?) -> [DbFilter] {
        if let list = view?.filter { return list }
        return (view?.filters ?? [:]).sorted { $0.key < $1.key }.map { prop, wanted in
            wanted.isEmpty ? DbFilter(prop: prop, op: FilterOp.empty.rawValue) : DbFilter(prop: prop, op: FilterOp.is.rawValue, values: [wanted])
        }
    }

    /// Con qué empieza un filtro nuevo de cada tipo (el más corriente, como en Notion).
    static func starter(for def: PropDef) -> DbFilter {
        switch def.type {
        case .title, .text, .url: return DbFilter(prop: def.id, op: FilterOp.contains.rawValue)
        case .number: return DbFilter(prop: def.id, op: FilterOp.equal.rawValue)
        case .select, .multiSelect: return DbFilter(prop: def.id, op: FilterOp.is.rawValue)
        case .date: return DbFilter(prop: def.id, op: FilterOp.onOrAfter.rawValue, value: "today")
        case .checkbox: return DbFilter(prop: def.id, op: FilterOp.checked.rawValue)
        }
    }

    /// Si el filtro tiene todo lo que necesita. Uno a medias no quita ninguna fila.
    static func isComplete(_ f: DbFilter) -> Bool {
        guard let op = FilterOp(rawValue: f.op) else { return false }
        let value = f.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch op {
        case .empty, .notEmpty, .checked, .unchecked, .thisWeek, .thisMonth: return true
        case .is, .isNot: return !(f.values ?? []).isEmpty || !value.isEmpty
        case .contains, .notContains: return !value.isEmpty
        case .equal, .notEqual, .greater, .less, .greaterOrEqual, .lessOrEqual: return number(value) != nil
        case .before, .after, .onOrBefore, .onOrAfter: return day(value) != nil
        }
    }

    // MARK: Filtrar y ordenar

    /// Las filas que se ven: las que cumplen los filtros, en el orden guardado. Filtros y orden de propiedades que ya no
    /// existen no cuentan.
    static func apply(_ rows: [PageMeta], view: DbView?, schema: [PropDef], today: Date = Date()) -> [PageMeta] {
        var out = rows
        for f in filters(view) where isComplete(f) {
            guard let def = schema.first(where: { $0.id == f.prop }) else { continue }
            out = out.filter { matches($0, f, def, today: today) }
        }
        return sorted(out, by: view?.sort, schema: schema)
    }

    static func matches(_ row: PageMeta, _ f: DbFilter, _ def: PropDef, today: Date = Date()) -> Bool {
        guard let op = FilterOp(rawValue: f.op), isComplete(f) else { return true }
        let v: PropValue? = def.type == .title ? .text(row.title) : row.props?[def.id]
        let text = def.type == .checkbox ? "" : (v?.display ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = (f.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let on = v?.isTrue ?? false
        switch op {
        case .empty: return def.type == .checkbox ? !on : text.isEmpty
        case .notEmpty: return def.type == .checkbox ? on : !text.isEmpty
        case .checked: return on
        case .unchecked: return !on
        case .contains: return norm(text).contains(norm(wanted))
        case .notContains: return !norm(text).contains(norm(wanted))
        case .is, .isNot:
            let hit: Bool
            if let list = f.values, !list.isEmpty {
                hit = (v?.strings ?? []).contains { list.contains($0) }
            } else if def.type == .date {
                hit = !text.isEmpty && String(text.prefix(10)) == day(wanted, today: today)
            } else if def.type == .number, let n = number(v), let target = number(wanted) {
                hit = n == target
            } else {
                hit = norm(text) == norm(wanted)
            }
            return op == .is ? hit : !hit
        case .equal, .notEqual, .greater, .less, .greaterOrEqual, .lessOrEqual:
            guard let target = number(wanted) else { return true }
            guard let n = number(v) else { return op == .notEqual }
            switch op {
            case .equal: return n == target
            case .notEqual: return n != target
            case .greater: return n > target
            case .less: return n < target
            case .greaterOrEqual: return n >= target
            default: return n <= target
            }
        case .before, .after, .onOrBefore, .onOrAfter:
            guard let target = day(wanted, today: today) else { return true }
            guard !text.isEmpty else { return false }
            let d = String(text.prefix(10))
            switch op {
            case .before: return d < target
            case .after: return d > target
            case .onOrBefore: return d <= target
            default: return d >= target
            }
        case .thisWeek, .thisMonth:
            guard !text.isEmpty else { return false }
            let d = String(text.prefix(10))
            if op == .thisMonth { return d.prefix(7) == dayFormat.string(from: today).prefix(7) }
            guard let week = weekCalendar.dateInterval(of: .weekOfYear, for: today) else { return false }
            let first = dayFormat.string(from: week.start)
            let last = dayFormat.string(from: weekCalendar.date(byAdding: .day, value: 6, to: week.start) ?? week.start)
            return d >= first && d <= last
        }
    }

    /// Ordena por una propiedad. Las filas sin valor van al final en los dos sentidos; las que empatan, como estaban.
    /// Una selección se ordena como sus opciones (Pendiente, En curso, Hecho), no por el abecedario, como en Notion.
    static func sorted(_ rows: [PageMeta], by sort: DbSort?, schema: [PropDef]) -> [PageMeta] {
        guard let sort, let def = schema.first(where: { $0.id == sort.prop }) else { return rows }
        let rank = Dictionary((def.options ?? []).enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let keyed = rows.enumerated().map { (index: $0.offset, row: $0.element, key: key($0.element, def, rank)) }
        return keyed.sorted { a, b in
            switch (a.key, b.key) {
            case (nil, nil): return a.index < b.index
            case (nil, _): return false
            case (_, nil): return true
            case let (ka?, kb?):
                let order = compare(ka, kb)
                if order == .orderedSame { return a.index < b.index }
                return sort.descending ? order == .orderedDescending : order == .orderedAscending
            }
        }.map { $0.row }
    }

    private enum SortKey { case number(Double), text(String), option(Int, String) }

    private static func key(_ row: PageMeta, _ def: PropDef, _ rank: [String: Int]) -> SortKey? {
        let v: PropValue? = def.type == .title ? .text(row.title) : row.props?[def.id]
        switch def.type {
        case .checkbox: return .number((v?.isTrue ?? false) ? 1 : 0)
        case .number: return number(v).map { .number($0) }
        case .select, .multiSelect:
            guard let first = (v?.strings ?? []).first(where: { !$0.isEmpty }) else { return nil }
            return .option(rank[first] ?? Int.max, first)
        default:
            let t = (v?.display ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : .text(t)
        }
    }

    private static func compare(_ a: SortKey, _ b: SortKey) -> ComparisonResult {
        switch (a, b) {
        case let (.number(x), .number(y)): return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        case let (.option(i, x), .option(j, y)):
            if i != j { return i < j ? .orderedAscending : .orderedDescending }
            return x.localizedStandardCompare(y)
        case let (.text(x), .text(y)): return x.localizedStandardCompare(y)
        default: return .orderedSame
        }
    }

    // MARK: Cómo se dice

    /// Los dos sentidos de ordenar una propiedad, para poner detrás de «Ordenar»: (subiendo, bajando).
    static func sortLabels(_ type: PropType) -> (up: String, down: String) {
        switch type {
        case .number: return ("de menor a mayor", "de mayor a menor")
        case .date: return ("de más antigua a más reciente", "de más reciente a más antigua")
        case .select, .multiSelect: return ("como sus opciones", "al revés que sus opciones")
        case .checkbox: return ("con las sin marcar primero", "con las marcadas primero")
        default: return ("de la A a la Z", "de la Z a la A")
        }
    }

    /// Un filtro en pocas palabras: «Estado: Hecho, En curso», «Precio > 10», «Fecha desde hoy».
    static func label(_ f: DbFilter, _ def: PropDef) -> String {
        guard let op = FilterOp(rawValue: f.op) else { return def.name }
        let name = op.label(for: def.type)
        switch op.input(for: def.type) {
        case .none: return "\(def.name): \(name)"
        case .options:
            let list = (f.values ?? []).joined(separator: ", ")
            if list.isEmpty { return "\(def.name) \(name) …" }
            return op == .is && def.type == .select ? "\(def.name): \(list)" : "\(def.name) \(name) \(list)"
        case .day: return "\(def.name) \(name) \(prettyDay(f.value) ?? "…")"
        case .text:
            let t = f.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(def.name) \(name) " + (t.isEmpty ? "…" : "«\(t)»")
        case .number:
            let t = f.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(def.name) \(name) " + (t.isEmpty ? "…" : t)
        }
    }

    /// Para los asistentes: cómo está guardada la vista («ordenada por Fecha, de más reciente a más antigua · filtros: …»).
    /// nil si no tiene orden ni filtros.
    static func describe(_ view: DbView?, schema: [PropDef]) -> String? {
        var parts: [String] = []
        if let sort = view?.sort, let def = schema.first(where: { $0.id == sort.prop }) {
            let labels = sortLabels(def.type)
            parts.append("ordenada por \(def.name), \(sort.descending ? labels.down : labels.up)")
        }
        let active = filters(view).filter { f in isComplete(f) && schema.contains { $0.id == f.prop } }
        if !active.isEmpty {
            parts.append("filtros: " + active.compactMap { f in schema.first { $0.id == f.prop }.map { label(f, $0) } }.joined(separator: "; "))
        }
        return parts.isEmpty ? nil : "Vista guardada en la app: " + parts.joined(separator: " · ")
    }

    // MARK: Ayudas

    static func number(_ v: PropValue?) -> Double? {
        guard let v else { return nil }
        if case .number(let n) = v { return n }
        return number(v.display)
    }

    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return t.isEmpty ? nil : Double(t)
    }

    /// El día de un filtro como AAAA-MM-DD: "today" (o "hoy") es el de hoy.
    static func day(_ s: String?, today: Date = Date()) -> String? {
        let t = (s ?? "").trimmingCharacters(in: .whitespaces)
        if t == "today" || norm(t) == "hoy" { return dayFormat.string(from: today) }
        return dayFormat.date(from: String(t.prefix(10))).map { dayFormat.string(from: $0) }
    }

    static func date(_ s: String?) -> Date? {
        guard let d = day(s) else { return nil }
        return dayFormat.date(from: d)
    }

    static func dayString(_ d: Date) -> String { dayFormat.string(from: d) }

    static func prettyDay(_ s: String?) -> String? {
        let t = (s ?? "").trimmingCharacters(in: .whitespaces)
        if t == "today" || norm(t) == "hoy" { return "hoy" }
        guard let d = date(t) else { return nil }
        return prettyFormat.string(from: d)
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let prettyFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    /// Semanas de lunes a domingo, como en España.
    private static let weekCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }()
}
