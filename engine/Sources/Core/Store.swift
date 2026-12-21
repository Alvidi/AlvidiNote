// Almacén de AlvidiNote: cada página es un archivo Markdown con una cabecera JSON.
// Nada se borra: archivar solo marca la página, y cada cambio deja copia en historial/.
import Foundation

// MARK: - Modelo

enum PropType: String, Codable, CaseIterable, Identifiable {
    case title, text, number, select, multiSelect = "multi_select", date, checkbox, url
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "Título"
        case .text: return "Texto"
        case .number: return "Número"
        case .select: return "Selección"
        case .multiSelect: return "Etiquetas"
        case .date: return "Fecha"
        case .checkbox: return "Casilla"
        case .url: return "Enlace"
        }
    }
    var symbol: String {
        switch self {
        case .title: return "textformat"
        case .text: return "text.alignleft"
        case .number: return "number"
        case .select: return "chevron.down.circle"
        case .multiSelect: return "tag"
        case .date: return "calendar"
        case .checkbox: return "checkmark.square"
        case .url: return "link"
        }
    }
}

struct SelectOption: Codable, Hashable { var name: String; var color: String }

struct PropDef: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var type: PropType
    var options: [SelectOption]?
}

struct DbView: Codable, Hashable {
    var kind: String        // "table" | "board"
    var groupBy: String?
    var widths: [String: Double]?   // ancho de cada columna en la tabla
    var budget: BudgetConfig?       // si es una tabla de gastos: qué columnas usar para el total
    /// La propiedad de fecha conectada al calendario: sus filas salen en el Calendario de la app, en su día.
    var calendar: String?
    /// La propiedad por la que se agrupa la tabla (una selección): las filas salen por apartados.
    var tableGroup: String?
    /// (Antiguo) Filtros de la tabla: de cada propiedad, la opción que tienen que tener las filas ("" = sin valor).
    /// Se sigue leyendo; al cambiar los filtros pasan a `filter`.
    var filters: [String: String]?
    /// El orden guardado de las filas (DbRules.swift): {"prop": "fecha", "dir": "desc"}.
    var sort: DbSort?
    /// Los filtros guardados (DbRules.swift): [{"prop": "estado", "op": "is", "values": ["Hecho"]}, …]. Se cumplen todos.
    var filter: [DbFilter]?
}

/// Tabla de gastos: precio × periodicidad, contando solo los activos.
struct BudgetConfig: Codable, Hashable {
    var price: String
    var period: String
    var active: String?
}

enum Budget {
    /// Cuántas veces al año se paga según el texto del periodo.
    static func timesPerYear(_ period: String) -> Double? {
        let p = norm(period.trimmingCharacters(in: .whitespaces))
        if p.isEmpty { return nil }
        if p.hasPrefix("dia") || p.hasPrefix("diario") { return 365 }
        if p.hasPrefix("semana") { return 52 }
        if p.hasPrefix("mes") || p.hasPrefix("mensual") { return 12 }
        if p.hasPrefix("trimes") { return 4 }
        if p.hasPrefix("semest") { return 2 }
        if p.hasPrefix("ano") || p.hasPrefix("anual") || p.hasPrefix("año") { return 1 }
        if p.hasPrefix("una vez") || p.hasPrefix("unico") { return 1 }
        return nil
    }

    static func price(_ row: PageMeta, _ cfg: BudgetConfig) -> Double? {
        guard let v = row.props?[cfg.price] else { return nil }
        if case .number(let n) = v { return n }
        return Double(v.display.replacingOccurrences(of: ",", with: ".").filter { "0123456789.-".contains($0) })
    }

    static func isActive(_ row: PageMeta, _ cfg: BudgetConfig) -> Bool {
        guard let key = cfg.active else { return true }
        return row.props?[key]?.isTrue ?? false
    }

    /// Coste al año de una fila (sin mirar si está activa).
    static func yearly(_ row: PageMeta, _ cfg: BudgetConfig) -> Double? {
        guard let p = price(row, cfg), let t = timesPerYear(row.props?[cfg.period]?.display ?? "") else { return nil }
        return p * t
    }

    static func total(_ rows: [PageMeta], _ cfg: BudgetConfig) -> (yearly: Double, activeCount: Int) {
        var sum = 0.0, n = 0
        for r in rows where !r.archived && isActive(r, cfg) {
            if let y = yearly(r, cfg) { sum += y; n += 1 }
        }
        return (sum, n)
    }

    private static let euroFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "EUR"
        f.locale = Locale(identifier: "es_ES")
        return f
    }()

    static func euros(_ v: Double) -> String {
        euroFormatter.string(from: NSNumber(value: v)) ?? String(format: "%.2f €", v)
    }
}

func budgetSchema() -> [PropDef] {
    [PropDef(id: "gasto", name: "Gasto", type: .title),
     PropDef(id: "activo", name: "Estado", type: .checkbox),
     PropDef(id: "precio", name: "Precio (€)", type: .number),
     PropDef(id: "periodo", name: "Periodo", type: .select, options: [
        SelectOption(name: "Mes", color: "blue"),
        SelectOption(name: "Año", color: "purple"),
        SelectOption(name: "Semana", color: "orange"),
        SelectOption(name: "Trimestre", color: "pink")]),
     PropDef(id: "categoria", name: "Categoría", type: .select, options: [])]
}

let budgetView = DbView(kind: "table", widths: ["gasto": 240, "activo": 80, "precio": 120, "periodo": 130, "categoria": 160],
                        budget: BudgetConfig(price: "precio", period: "periodo", active: "activo"))

enum PropValue: Codable, Hashable {
    case text(String), number(Double), bool(Bool), list([String])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .text(s) }
        else if let l = try? c.decode([String].self) { self = .list(l) }
        else { self = .text("") }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .list(let l): try c.encode(l)
        }
    }
    var strings: [String] {
        switch self {
        case .text(let s): return s.isEmpty ? [] : [s]
        case .list(let l): return l
        case .number(let n): return [PropValue.format(n)]
        case .bool(let b): return b ? ["✓"] : []
        }
    }
    var display: String {
        switch self {
        case .bool(let b): return b ? "✓" : ""
        default: return strings.joined(separator: ", ")
        }
    }
    var isTrue: Bool { if case .bool(let b) = self { return b }; return false }
    static func format(_ n: Double) -> String {
        n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n)
    }
}

/// Un enlace a algo de fuera de la app: una carpeta, un archivo, un programa o una web. Se enlaza, no se copia.
struct ProjectAccess: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    /// Una ruta del Mac o una dirección web.
    var target: String
}

struct PageMeta: Codable, Hashable, Identifiable {
    var id: String
    var title: String = ""
    var icon: String?
    var parent: String?
    var type: String = "page"          // "page" | "database" | "pizarra"
    var order: Double = 0
    var archived: Bool = false
    var created: String
    var updated: String
    var schema: [PropDef]?
    var view: DbView?
    var props: [String: PropValue]?
    /// Página bloqueada: no se puede editar hasta que el usuario la desbloquee.
    var locked: Bool?

    /// Portada: una imagen de adjuntos ("adjunto:nombre.jpg").
    var cover: String?
    /// Página a todo lo ancho.
    var wide: Bool?
    /// (Antiguo) Los enlaces de la página cuando se guardaban aquí. Al abrir la app pasan a ser bloques
    /// dentro de su texto y esto se vacía; solo se conserva para poder leer datos de versiones anteriores.
    var accesos: [ProjectAccess]?
    /// Color con el que se distingue la página en la barra lateral (para separar proyectos a la vista).
    var color: String?
    /// Los enlaces de esta página ya están puestos como bloques en su texto.
    var widgets: Bool?

    var isDatabase: Bool { type == "database" }
    /// Una pizarra para dibujar: su contenido son los trazos.
    var isWhiteboard: Bool { type == "pizarra" }
    var isLocked: Bool { locked == true }
    /// El icono puede ser un emoji o una imagen de adjuntos ("adjunto:nombre.png").
    var iconFile: String? { icon.flatMap { $0.hasPrefix("adjunto:") ? String($0.dropFirst(8)) : nil } }
    var emoji: String? { icon.flatMap { $0.isEmpty || $0.hasPrefix("adjunto:") ? nil : $0 } }
    var coverFile: String? { cover.flatMap { $0.hasPrefix("adjunto:") ? String($0.dropFirst(8)) : nil } }
    var displayTitle: String { title.trimmingCharacters(in: .whitespaces).isEmpty ? "Sin título" : title }
}

struct Page: Hashable {
    var meta: PageMeta
    var content: String
    /// La cabecera del archivo cuando no se ha podido leer (estropeada a mano, o de otra versión de la app).
    /// Se conserva letra por letra al guardar: el texto se sigue guardando, pero la cabecera no se pisa.
    var brokenHeader: String? = nil
}

struct StoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ m: String) { message = m }
}

let optionColors = ["gray", "brown", "orange", "yellow", "green", "blue", "purple", "pink", "red"]

// Crear un formateador de fechas es caro: se hacen una vez y se reutilizan.
private let isoFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
private let isoPlain: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

func nowISO() -> String { isoFractional.string(from: Date()) }

func parseISO(_ s: String) -> Date? { isoFractional.date(from: s) ?? isoPlain.date(from: s) }

func newId(_ length: Int = 10) -> String {
    let alphabet = Array("abcdefghijkmnopqrstuvwxyz23456789")
    return String((0..<length).map { _ in alphabet.randomElement()! })
}

func norm(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_ES"))
}

func slugify(_ name: String) -> String {
    let base = norm(name).unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "_" }.joined()
    let collapsed = base.split(separator: "_").joined(separator: "_")
    return collapsed.isEmpty ? "campo" : String(collapsed.prefix(30))
}

func uniquePropId(_ schema: [PropDef], _ name: String) -> String {
    let base = slugify(name)
    var id = base, i = 2
    while schema.contains(where: { $0.id == id }) { id = "\(base)_\(i)"; i += 1 }
    return id
}

func nextColor(_ used: [String]) -> String {
    optionColors.first { $0 != "gray" && !used.contains($0) } ?? optionColors[(used.count + 1) % optionColors.count]
}

/// Tareas: un tablero tipo Trello, con una columna por estado.
func tasksSchema() -> [PropDef] {
    [PropDef(id: "tarea", name: "Tarea", type: .title),
     PropDef(id: "estado", name: "Estado", type: .select, options: [
        SelectOption(name: "Por hacer", color: "gray"),
        SelectOption(name: "En curso", color: "blue"),
        SelectOption(name: "Hecho", color: "green")]),
     PropDef(id: "fecha", name: "Fecha", type: .date),
     PropDef(id: "etiquetas", name: "Etiquetas", type: .multiSelect, options: [])]
}

let tasksView = DbView(kind: "board", groupBy: "estado")

func defaultSchema() -> [PropDef] {
    [PropDef(id: "nombre", name: "Nombre", type: .title),
     PropDef(id: "estado", name: "Estado", type: .select, options: [
        SelectOption(name: "Pendiente", color: "gray"),
        SelectOption(name: "En curso", color: "blue"),
        SelectOption(name: "Hecho", color: "green")])]
}

/// Convierte un valor escrito por una persona o una IA al tipo de la propiedad. nil = vacío.
func coerce(_ def: PropDef, _ value: Any?) -> PropValue? {
    guard let value, !(value is NSNull) else { return nil }
    let s: String = {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let l = value as? [Any] { return l.map { "\($0)" }.joined(separator: ",") }
        return "\(value)"
    }()
    switch def.type {
    case .number:
        if let n = value as? NSNumber, !(value is Bool) { return .number(n.doubleValue) }
        guard let n = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) else { return nil }
        return .number(n)
    case .checkbox:
        if let b = value as? Bool { return .bool(b) }
        let t = norm(s.trimmingCharacters(in: .whitespaces))
        return .bool(["true", "si", "yes", "1", "x", "✓", "hecho"].contains(t))
    case .multiSelect:
        let items: [String] = (value as? [Any])?.map { "\($0)" } ?? s.split(separator: ",").map(String.init)
        let clean = items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return clean.isEmpty ? nil : .list(clean)
    case .date:
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : .text(String(t.prefix(10)))
    default:
        return s.isEmpty ? nil : .text(s)
    }
}

/// Añade al esquema las opciones nuevas que aparezcan en los valores. Devuelve true si cambió.
@discardableResult
func ensureOptions(_ schema: inout [PropDef], _ props: [String: PropValue]) -> Bool {
    var changed = false
    for i in schema.indices where schema[i].type == .select || schema[i].type == .multiSelect {
        guard let v = props[schema[i].id] else { continue }
        var opts = schema[i].options ?? []
        for name in v.strings where !opts.contains(where: { $0.name == name }) {
            opts.append(SelectOption(name: name, color: nextColor(opts.map(\.color))))
            changed = true
        }
        schema[i].options = opts
    }
    return changed
}

// MARK: - Almacén

final class Store {
    let root: URL
    let pagesDir: URL
    let historyDir: URL
    let filesDir: URL
    private var cache: [String: (mtime: Date, meta: PageMeta)] = [:] { didSet { recent = nil } }
    /// La última lista, válida un cuarto de segundo: abrir una página la pide varias veces seguidas, y cada vez
    /// suponía mirar la fecha de todos los archivos. Cualquier cambio hecho desde aquí la invalida al momento.
    private var recent: (at: TimeInterval, list: [PageMeta], folder: Date?)?
    /// Texto de cada página ya limpio para buscar. Se rehace solo cuando el archivo cambia.
    private var searchCache: [String: (mtime: Date, flat: String, normalized: String)] = [:]
    private let fm = FileManager.default

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    init(root: URL) throws {
        self.root = root
        pagesDir = root.appendingPathComponent("paginas", isDirectory: true)
        historyDir = root.appendingPathComponent("historial", isDirectory: true)
        filesDir = root.appendingPathComponent("adjuntos", isDirectory: true)
        for d in [root, pagesDir, historyDir, filesDir] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Git ignora esta carpeta entera, esté donde esté: tus datos nunca se suben a GitHub.
        let gi = root.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: gi.path) {
            try? "# Datos personales de AlvidiNote: Git no debe subir nada de aquí.\n*\n".write(to: gi, atomically: true, encoding: .utf8)
        }
        let readme = root.appendingPathComponent("LEEME.txt")
        if !fm.fileExists(atPath: readme.path) {
            try? """
            Esta carpeta es tu cuaderno de AlvidiNote.

            paginas/    una página por archivo (Markdown; se abre con cualquier editor)
            historial/  versiones anteriores de cada página
            adjuntos/   imágenes y archivos

            AlvidiNote nunca borra nada: lo que archivas se queda aquí.
            """.write(to: readme, atomically: true, encoding: .utf8)
        }
    }

    static func isDataFolder(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("paginas").path)
    }

    private func fileURL(_ id: String) throws -> URL {
        guard id.range(of: "^[A-Za-z0-9_-]{4,64}$", options: .regularExpression) != nil else {
            throw StoreError("Identificador de página no válido: \(id)")
        }
        return pagesDir.appendingPathComponent(id + ".md")
    }

    // MARK: Lectura y escritura

    func parse(_ original: String, id: String) -> Page {
        // Un archivo guardado desde otro editor puede traer saltos de línea de Windows: se leen igual.
        let raw = original.contains("\r\n") ? original.replacingOccurrences(of: "\r\n", with: "\n") : original
        var content = raw
        var meta = PageMeta(id: id, created: "1970-01-01T00:00:00Z", updated: "1970-01-01T00:00:00Z")
        var broken: String?
        if raw.hasPrefix("---\n"), let end = raw.range(of: "\n---\n", range: raw.index(raw.startIndex, offsetBy: 4)..<raw.endIndex) {
            let header = String(raw[raw.index(raw.startIndex, offsetBy: 4)..<end.lowerBound])
            let data = Data(header.utf8)
            if let m = try? JSONDecoder().decode(PageMeta.self, from: data) {
                meta = m
            } else if let m = Store.metaFillingGaps(data, id: id) {
                // Le faltaba algún dato (por ejemplo, tocada a mano): se completa con lo de siempre.
                meta = m
            } else {
                // No se entiende: se enseña como aviso y, al guardar, la cabecera se deja tal cual estaba.
                broken = header
                meta.title = "⚠️ Página que no se puede leer bien (\(id))"
            }
            content = String(raw[end.upperBound...])
            if content.hasPrefix("\n") { content.removeFirst() }
        }
        meta.id = id
        return Page(meta: meta, content: content, brokenHeader: broken)
    }

    /// Una cabecera a la que le falta algún dato obligatorio (título, orden, fechas…): se rellena con el valor de
    /// siempre. Si lo que falla es otra cosa (un JSON roto, un tipo de propiedad que no se conoce), no se adivina: nil.
    static func metaFillingGaps(_ data: Data, id: String) -> PageMeta? {
        guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // Sin fecha: la otra fecha si la tiene, y si no, ahora (mejor que una fecha de 1970).
        let now = ISO8601DateFormatter().string(from: Date())
        let created = (obj["created"] as? String) ?? (obj["updated"] as? String) ?? now
        let updated = (obj["updated"] as? String) ?? created
        let defaults: [String: Any] = ["id": id, "title": "", "type": "page", "order": 0, "archived": false,
                                       "created": created, "updated": updated]
        for (key, value) in defaults where obj[key] == nil || obj[key] is NSNull { obj[key] = value }
        guard let fixed = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return try? JSONDecoder().decode(PageMeta.self, from: fixed)
    }

    func serialize(_ page: Page) -> String {
        let body = Store.body(page.content)
        if let broken = page.brokenHeader { return "---\n\(broken)\n---\n\n\(body)\n" }
        let data = (try? Store.encoder.encode(page.meta)) ?? Data("{}".utf8)
        let header = String(decoding: data, as: UTF8.self)
        return "---\n\(header)\n---\n\n\(body)\n"
    }

    /// El texto tal como se guarda: sin líneas vacías al principio ni espacios al final, pero con la sangría de su primera
    /// línea, que es parte del texto (un bloque de código sangrado, una lista que empieza más adentro).
    static func body(_ content: String) -> String {
        guard let first = content.firstIndex(where: { !$0.isWhitespace }), let last = content.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        let lineStart = content[..<first].lastIndex(where: { $0.isNewline }).map { content.index(after: $0) } ?? content.startIndex
        return String(content[lineStart...last])
    }

    private func write(_ page: Page) throws {
        let url = try fileURL(page.meta.id)
        try serialize(page).write(to: url, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        cache[page.meta.id] = nil
    }

    /// Lo que se sabía de la lista ya no vale (algo ha cambiado en el disco, quizá desde otro programa).
    func forgetRecent() { recent = nil }

    func list() -> [PageMeta] {
        let now: TimeInterval = ProcessInfo.processInfo.systemUptime
        if let recent, now - recent.at < 0.25 { return recent.list }
        // Si la carpeta de páginas no ha cambiado (nada creado, borrado ni guardado: esta app y el conector guardan
        // cambiando el archivo entero, y eso cambia la fecha de la carpeta), la última lista sigue valiendo un rato.
        // Mirar la fecha de cada página al abrir cada página era lo que más tardaba en «leer». Lo que otro programa
        // reescriba encima del mismo archivo se ve como mucho medio minuto después (o al instante con `forgetRecent`).
        let folder = (try? fm.attributesOfItem(atPath: pagesDir.path))?[.modificationDate] as? Date
        if let recent, let folder, recent.folder == folder, now - recent.at < 30 { return recent.list }
        var out: [PageMeta] = []
        var seen = Set<String>()
        // Las fechas se piden todas de una vez al leer la carpeta: preguntarlas archivo por archivo era lo lento.
        let wanted: [URLResourceKey] = [.contentModificationDateKey]
        let files: [URL] = (try? fm.contentsOfDirectory(at: pagesDir, includingPropertiesForKeys: wanted, options: [])) ?? []
        for url in files where url.pathExtension == "md" {
            let id = url.deletingPathExtension().lastPathComponent
            seen.insert(id)
            let stamp: Date? = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let mtime: Date = stamp ?? Date.distantPast
            if let hit = cache[id], hit.mtime == mtime { out.append(hit.meta); continue }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let meta = parse(raw, id: id).meta
            cache[id] = (mtime, meta)
            out.append(meta)
        }
        for id in cache.keys where !seen.contains(id) { cache[id] = nil; searchCache[id] = nil }
        let sorted = out.sorted { $0.order != $1.order ? $0.order < $1.order : $0.created < $1.created }
        recent = (ProcessInfo.processInfo.systemUptime, sorted, folder)
        return sorted
    }

    func exists(_ id: String) -> Bool {
        guard let url = try? fileURL(id) else { return false }
        return fm.fileExists(atPath: url.path)
    }

    func get(_ id: String) throws -> Page {
        let url = try fileURL(id)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { throw StoreError("No existe la página \(id)") }
        return parse(raw, id: id)
    }

    func children(of id: String?, includeArchived: Bool = false) -> [PageMeta] {
        list().filter { $0.parent == id && (includeArchived || !$0.archived) }
    }

    func ancestors(_ id: String) -> [PageMeta] {
        let all = Dictionary(list().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var path: [PageMeta] = []
        var cur = all[id]?.parent
        var guardSet = Set<String>()
        while let c = cur, !guardSet.contains(c), let p = all[c] {
            guardSet.insert(c); path.insert(p, at: 0); cur = p.parent
        }
        return path
    }

    func isHidden(_ id: String) -> Bool {
        let all = Dictionary(list().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var cur: String? = id
        var guardSet = Set<String>()
        while let c = cur, !guardSet.contains(c) {
            guardSet.insert(c)
            guard let p = all[c] else { return false }
            if p.archived { return true }
            cur = p.parent
        }
        return false
    }

    @discardableResult
    func create(title: String = "", parent: String? = nil, database: Bool = false, icon: String? = nil,
                content: String = "", props: [String: PropValue]? = nil, schema: [PropDef]? = nil, view: DbView? = nil) throws -> Page {
        if let parent, !exists(parent) { throw StoreError("No existe la página padre \(parent)") }
        let siblings = children(of: parent, includeArchived: true)
        let now = nowISO()
        var meta = PageMeta(id: newId(), title: title, icon: icon, parent: parent, type: database ? "database" : "page",
                            order: (siblings.map(\.order).max() ?? 0) + 1, archived: false, created: now, updated: now)
        if database { meta.schema = schema ?? defaultSchema(); meta.view = view ?? DbView(kind: "table") }
        if let props, !props.isEmpty { meta.props = props }
        let page = Page(meta: meta, content: content)
        try write(page)
        return page
    }

    /// Aplica un cambio, guarda copia de la versión anterior y escribe.
    /// `keepingChangesSince`: la fecha de la versión que tenía delante quien escribe (el editor). Si la del disco es
    /// otra, alguien la ha cambiado entretanto (un asistente, otro programa): esa versión se guarda siempre en el
    /// historial antes de escribir encima, para que no se pierda sin dejar rastro.
    @discardableResult
    func update(_ id: String, keepingChangesSince known: String? = nil, _ change: (inout Page) throws -> Void) throws -> Page {
        let prev = try get(id)
        if let known, !known.isEmpty, prev.meta.updated != known {
            snapshot(prev, force: true)
            Journal.log("Página [\(id)]: había cambiado desde fuera mientras se escribía en ella; esa versión queda en su historial")
        }
        var next = prev
        try change(&next)
        next.meta.id = id
        // Con la cabecera estropeada, su fecha de creación no es la de verdad: no se copia (al restaurar, vale la de la copia).
        if prev.brokenHeader == nil { next.meta.created = prev.meta.created }
        if let p = next.meta.parent, p != prev.meta.parent {
            if p == id || ancestors(p).contains(where: { $0.id == id }) { throw StoreError("No se puede mover una página dentro de sí misma") }
            if !exists(p) { throw StoreError("No existe la página destino") }
        }
        if next.meta.props?.isEmpty == true { next.meta.props = nil }
        var a = prev, b = next
        a.meta.updated = ""; b.meta.updated = ""
        if serialize(a) == serialize(b) { return prev }
        next.meta.updated = nowISO()
        snapshot(prev)
        try write(next)
        return next
    }

    /// Borra para siempre una página, todo lo que tiene dentro y su historial. Solo se usa desde el Archivo, con confirmación.
    func deleteForever(_ id: String) throws {
        defer { recent = nil }
        let all = list()
        var doomed: [String] = [id]
        var i = 0
        while i < doomed.count {
            let cur = doomed[i]
            doomed.append(contentsOf: all.filter { $0.parent == cur }.map(\.id))
            i += 1
        }
        for d in doomed {
            let file = try fileURL(d)
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            let hist = historyFolder(d)
            if fm.fileExists(atPath: hist.path) { try? fm.removeItem(at: hist) }
            cache[d] = nil
        }
    }

    // MARK: Historial

    private func historyFolder(_ id: String) -> URL { historyDir.appendingPathComponent(id, isDirectory: true) }

    /// Guarda la versión anterior si la última copia tiene más de 5 minutos.
    private func snapshot(_ prev: Page, force: Bool = false) {
        let dir = historyFolder(prev.meta.id)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if !force, let last = history(prev.meta.id).first, Date().timeIntervalSince(last.date) < 300 { return }
        let stamp = nowISO().replacingOccurrences(of: ":", with: "-")
        try? serialize(prev).write(to: dir.appendingPathComponent(stamp + ".md"), atomically: true, encoding: .utf8)
    }

    struct Version: Identifiable, Hashable { let id: String; let date: Date }

    /// Guarda una copia de la página tal como está ahora, antes de un cambio grande hecho desde fuera (un asistente),
    /// salvo que ya haya una de hace menos de un minuto.
    func checkpoint(_ id: String) {
        guard let page = try? get(id) else { return }
        if let last = history(id).first, Date().timeIntervalSince(last.date) < 60 { return }
        snapshot(page, force: true)
    }

    func history(_ id: String) -> [Version] {
        let names = (try? fm.contentsOfDirectory(atPath: historyFolder(id).path)) ?? []
        return names.filter { $0.hasSuffix(".md") }.compactMap { name -> Version? in
            let v = String(name.dropLast(3))
            let iso = v.replacingOccurrences(of: #"T(\d\d)-(\d\d)-(\d\d)"#, with: "T$1:$2:$3", options: .regularExpression)
            guard let d = parseISO(iso) else { return nil }
            return Version(id: v, date: d)
        }.sorted { $0.date > $1.date }
    }

    func version(_ id: String, _ v: String) throws -> Page {
        let url = historyFolder(id).appendingPathComponent(v + ".md")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { throw StoreError("No existe esa versión") }
        return parse(raw, id: id)
    }

    @discardableResult
    func restore(_ id: String, version v: String) throws -> Page {
        let old = try version(id, v)
        snapshot(try get(id), force: true)
        return try update(id) { p in
            let keep = p.meta
            // Si la cabecera de ahora no se puede leer, su sitio tampoco se sabe: vale el de la copia.
            let readable = p.brokenHeader == nil
            p = old
            p.meta.archived = false
            if readable {
                p.meta.parent = keep.parent
                p.meta.order = keep.order
            }
        }
    }

    // MARK: Búsqueda

    struct Hit: Identifiable { let meta: PageMeta; let snippet: String; var id: String { meta.id } }

    static func plainText(_ md: String) -> String {
        var s = md.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|[*+-]|\d+\.|>)\s+(\[[ xX]\]\s+)?"#, with: "", options: .regularExpression)
        return s.replacingOccurrences(of: #"[*_`~]"#, with: "", options: .regularExpression)
    }

    /// Busca en títulos, texto y propiedades. Con varias palabras, valen las páginas que las tienen todas (en el
    /// título o en el texto, juntas o separadas); la frase exacta puntúa más.
    func search(_ query: String, limit: Int = 20) -> [Hit] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        let words = q.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        var hits: [(Hit, Double)] = []
        for meta in list() {
            let title = norm(meta.title)
            let text = searchText(meta)
            let body = text?.normalized ?? ""
            var score: Double = title.contains(q) ? (title.hasPrefix(q) ? 3 : 2) : 0
            if body.contains(q) { score += 1 }
            if score == 0, words.count > 1, words.allSatisfy({ title.contains($0) || body.contains($0) }) {
                // Todas las palabras, aunque no vayan seguidas. Cuantas más estén en el título, mejor.
                score = 0.6 + 0.4 * Double(words.filter { title.contains($0) }.count) / Double(words.count)
            }
            guard score > 0 else { continue }
            var snippet = ""
            if let text {
                let n = text.normalized
                // El fragmento, alrededor de la frase; si no está entera, de la primera palabra que aparezca.
                let found = n.range(of: q).map { ($0, q.count) } ?? words.lazy.compactMap { w in n.range(of: w).map { ($0, w.count) } }.first
                if let (r, length) = found {
                    let pos = n.distance(from: n.startIndex, to: r.lowerBound)
                    let chars = Array(text.flat)
                    let start = max(0, pos - 50), end = min(chars.count, pos + length + 70)
                    if start < end { snippet = (start > 0 ? "…" : "") + String(chars[start..<end]).trimmingCharacters(in: .whitespaces) + "…" }
                }
            }
            hits.append((Hit(meta: meta, snippet: snippet), score - (meta.archived ? 2.5 : 0)))
        }
        return hits.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.meta.updated > $1.0.meta.updated }.prefix(limit).map(\.0)
    }

    /// El texto de una página preparado para buscar. Leer y limpiar cada archivo a cada tecla era lo lento del buscador.
    private func searchText(_ meta: PageMeta) -> (flat: String, normalized: String)? {
        guard let mtime = cache[meta.id]?.mtime else { return nil }
        if let hit = searchCache[meta.id], hit.mtime == mtime { return (hit.flat, hit.normalized) }
        guard let page = try? get(meta.id) else { return nil }
        // Una pizarra guarda trazos, no texto: no hay nada que buscar dentro.
        let content = meta.isWhiteboard ? "" : Store.plainText(page.content)
        let body = content + " " + (meta.props?.values.map(\.display).joined(separator: " ") ?? "")
        let flat = body.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let normalized = norm(flat)
        searchCache[meta.id] = (mtime, flat, normalized)
        return (flat, normalized)
    }

    // MARK: Adjuntos

    /// Copia un archivo a adjuntos/ y devuelve la ruta para usar en Markdown desde una página (../adjuntos/x.png).
    func saveAttachment(data: Data, name: String) throws -> String {
        let ext = (name as NSString).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let base = slugify((name as NSString).deletingPathExtension).replacingOccurrences(of: "_", with: "-")
        let fileName = "\(newId(6))-\(base)\(ext.isEmpty ? "" : "." + ext)"
        try data.write(to: filesDir.appendingPathComponent(fileName))
        return "../adjuntos/\(fileName)"
    }

    func resolve(markdownPath: String) -> URL? {
        if markdownPath.hasPrefix("http") { return URL(string: markdownPath) }
        let clean = markdownPath.removingPercentEncoding ?? markdownPath
        return pagesDir.appendingPathComponent(clean).standardizedFileURL
    }
}
