import SwiftUI
import AppKit

// El contenido de una página se guarda como un único Markdown, pero en pantalla se trocea en bloques:
// texto (editor), tablas simples (tablas Markdown), bases de datos insertadas (<!-- base:ID -->)
// y enlaces a subpáginas (<!-- pagina:ID -->), que se ven como una fila con su icono y su título.

enum EmbedKind { case table, database, budget, page, code, board, whiteboard, folder, app, web, recent, box, toggle, callout }

enum Segment: Identifiable, Equatable {
    case text(id: UUID, String)
    case table(id: UUID, [[String]])
    case database(id: UUID, String)
    case pageLink(id: UUID, String)
    /// Un bloque de código: su lenguaje y su texto. En el archivo es el ```lenguaje … ``` de siempre.
    case code(id: UUID, lang: String, text: String)
    /// Un bloque propio de la app dentro de la página: enlaces locales, enlaces web, lo editado hace poco…
    case widget(id: UUID, String)
    /// Un enlace suelto: una web, o una carpeta, archivo o programa de este Mac (se enlaza, no se copia).
    case link(id: UUID, name: String, target: String)
    /// Varios bloques puestos uno al lado de otro.
    case row(id: UUID, [Segment])
    /// Un cubo: una caja con título donde se meten bloques, para moverlos juntos.
    case box(id: UUID, title: String, [Segment])
    /// Un trozo de texto con marco propio. `kind` es «desplegable» (un título que esconde su texto; `head` es el
    /// título) o «destacado» (un aviso con icono y color de fondo; `head` es "icono | color").
    case note(id: UUID, kind: String, head: String, text: String, open: Bool)

    var id: UUID {
        switch self {
        case .text(let id, _), .table(let id, _), .database(let id, _), .pageLink(let id, _), .widget(let id, _), .row(let id, _), .box(let id, _, _), .link(let id, _, _): return id
        case .code(let id, _, _): return id
        case .note(let id, _, _, _, _): return id
        }
    }
    var isNote: Bool { if case .note = self { return true }; return false }
    var isText: Bool { if case .text = self { return true }; return false }
    var isBox: Bool { if case .box = self { return true }; return false }
    var isLink: Bool { if case .link = self { return true }; return false }
    /// Un bloque suelto de los que caben dentro de un cubo (ni texto, ni fila, ni otro cubo).
    var isPlain: Bool {
        switch self {
        case .text, .row, .box, .note: return false
        default: return true
        }
    }
}

enum Segments {
    static let dbMarker = try! NSRegularExpression(pattern: #"^<!-- base:([A-Za-z0-9_-]+) -->\s*$"#)

    static let pageMarker = try! NSRegularExpression(pattern: #"^<!-- pagina:([A-Za-z0-9_-]+(?: [a-z]+)?) -->\s*$"#)

    static let widgetMarker = try! NSRegularExpression(pattern: #"^<!-- widget:([a-z-]+) -->\s*$"#)
    static let linkMarker = try! NSRegularExpression(pattern: #"^<!-- enlace: (.*?) \| (.+) -->\s*$"#)
    static func linkLine(_ name: String, _ target: String) -> String {
        let clean = name.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "-->", with: "").replacingOccurrences(of: "\n", with: " ")
        return "<!-- enlace: \(clean) | \(target) -->"
    }
    static let rowStart = "<!-- fila -->"
    static let rowEnd = "<!-- /fila -->"
    static let boxStart = "<!-- cubo:"
    static let boxEnd = "<!-- /cubo -->"
    /// «<!-- desplegable: Título -->» (cerrado), «<!-- desplegable abierto: Título -->», «<!-- destacado: 💡 | blue -->».
    static let noteStart = try! NSRegularExpression(pattern: #"^<!-- (desplegable|destacado)( abierto)?:(.*)-->$"#)
    static func noteEnd(_ kind: String) -> String { "<!-- /\(kind) -->" }

    static func isTableLine(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
    static func isSeparator(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.range(of: #"^\|?(\s*:?-{2,}:?\s*\|)+\s*:?-{0,}:?\s*\|?$"#, options: .regularExpression) != nil
    }

    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = [], cur = "", escaped = false
        for ch in t {
            if escaped { cur.append(ch == "|" ? "|" : "\\\(ch)"); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(ch)
        }
        if escaped { cur.append("\\") }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    static func parse(_ md: String) -> [Segment] {
        var out: [Segment] = []
        var text: [String] = []
        var table: [String] = []
        var inFence = false
        func flushText() {
            // Tres o más líneas en blanco entre dos bloques son un hueco puesto a propósito: una línea vacía.
            if text.count >= 3, !out.isEmpty, text.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                out.append(.text(id: UUID(), ""))
                text = []
                return
            }
            // Las líneas en blanco pegadas a un bloque (tabla, enlace…) no se enseñan: solo separan en el archivo.
            while let f = text.first, f.trimmingCharacters(in: .whitespaces).isEmpty { text.removeFirst() }
            while let l = text.last, l.trimmingCharacters(in: .whitespaces).isEmpty { text.removeLast() }
            if !text.isEmpty { out.append(.text(id: UUID(), text.joined(separator: "\n"))); text = [] }
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            // Una sola línea con «|» no es una tabla: se queda como texto.
            if table.count < 2 || !isSeparator(table[1]) { text.append(contentsOf: table); table = []; return }
            flushText()
            var rows = [cells(table[0])] + table.dropFirst(2).map(cells)
            let width = rows.map(\.count).max() ?? 1
            rows = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
            out.append(.table(id: UUID(), rows))
            table = []
        }
        var codeLang = ""
        var code: [String] = []
        // Las líneas de una fila (bloques lado a lado), mientras se está dentro de una.
        var rowLines: [String]? = nil
        // Lo mismo para un cubo, con su título.
        var boxLines: [String]? = nil
        var boxTitle = ""
        // Y para un desplegable o un destacado: su texto se guarda tal cual hasta la línea que lo cierra.
        var noteLines: [String]? = nil
        var noteKind = "", noteHead = "", noteOpen = false
        for line in md.components(separatedBy: "\n") {
            if !inFence {
                let bare = line.trimmingCharacters(in: .whitespaces)
                if rowLines == nil, boxLines == nil {
                    if let lines = noteLines {
                        if bare == noteEnd(noteKind) {
                            out.append(.note(id: UUID(), kind: noteKind, head: noteHead, text: lines.joined(separator: "\n").trimmingCharacters(in: .newlines), open: noteOpen))
                            noteLines = nil
                        } else {
                            noteLines = lines + [line]
                        }
                        continue
                    }
                    let nsBare = bare as NSString
                    if let m = noteStart.firstMatch(in: bare, range: NSRange(location: 0, length: nsBare.length)) {
                        flushTable()
                        flushText()
                        noteKind = nsBare.substring(with: m.range(at: 1))
                        noteOpen = m.range(at: 2).location != NSNotFound
                        noteHead = nsBare.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
                        noteLines = []
                        continue
                    }
                }
                if rowLines == nil {
                    if boxLines == nil, bare.hasPrefix(boxStart), bare.hasSuffix("-->") {
                        flushTable()
                        flushText()
                        boxTitle = String(bare.dropFirst(boxStart.count).dropLast(3)).trimmingCharacters(in: .whitespaces)
                        boxLines = []
                        continue
                    }
                    if let lines = boxLines {
                        if bare == boxEnd {
                            // Dentro de un cubo van bloques sueltos; el texto que hubiera sale debajo para no perderlo.
                            let inner = parse(lines.joined(separator: "\n"))
                            var items: [Segment] = []
                            for seg in inner {
                                if case .row(_, let more) = seg { items.append(contentsOf: more.filter(\.isPlain)) } else if seg.isPlain { items.append(seg) }
                            }
                            out.append(.box(id: UUID(), title: boxTitle, items))
                            for case .text(_, let t) in inner where !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                out.append(.text(id: UUID(), t))
                            }
                            boxLines = nil
                        } else {
                            boxLines = lines + [line]
                        }
                        continue
                    }
                }
                if rowLines == nil, bare == rowStart {
                    flushTable()
                    flushText()
                    rowLines = []
                    continue
                }
                if let lines = rowLines {
                    if bare == rowEnd {
                        // Dentro de una fila solo van bloques; si alguien dejó texto, sale debajo para no perderlo.
                        let inner = parse(lines.joined(separator: "\n"))
                        let items = inner.filter { !$0.isText }
                        if items.count >= 2 { out.append(.row(id: UUID(), items)) } else { out.append(contentsOf: items) }
                        for case .text(_, let t) in inner where !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            out.append(.text(id: UUID(), t))
                        }
                        rowLines = nil
                    } else {
                        rowLines = lines + [line]
                    }
                    continue
                }
            }
            // El código va en su propio bloque: así no se puede «romper» borrando una comilla.
            if line.hasPrefix("```") {
                if inFence {
                    out.append(.code(id: UUID(), lang: codeLang, text: code.joined(separator: "\n")))
                    code = []
                } else {
                    flushTable()
                    flushText()
                    codeLang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                inFence.toggle()
                continue
            }
            if inFence { code.append(line); continue }
            if isTableLine(line) { table.append(line); continue }
            flushTable()
            let ns = line as NSString
            if !inFence, let m = dbMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushText()
                out.append(.database(id: UUID(), ns.substring(with: m.range(at: 1))))
                continue
            }
            if !inFence, let m = linkMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushText()
                out.append(.link(id: UUID(), name: ns.substring(with: m.range(at: 1)), target: ns.substring(with: m.range(at: 2))))
                continue
            }
            if !inFence, let m = widgetMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushText()
                out.append(.widget(id: UUID(), ns.substring(with: m.range(at: 1))))
                continue
            }
            if !inFence, let m = pageMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushText()
                out.append(.pageLink(id: UUID(), ns.substring(with: m.range(at: 1))))
                continue
            }
            text.append(line)
        }
        if inFence { out.append(.code(id: UUID(), lang: codeLang, text: code.joined(separator: "\n"))) }
        // Una fila sin cerrar (archivo tocado a mano): lo que tenía se trata como contenido normal.
        if let lines = rowLines { out.append(contentsOf: parse(lines.joined(separator: "\n"))) }
        if let lines = boxLines { out.append(contentsOf: parse(lines.joined(separator: "\n"))) }
        // Sin cerrar: se conserva igualmente, con lo que llevara.
        if let lines = noteLines {
            out.append(.note(id: UUID(), kind: noteKind, head: noteHead, text: lines.joined(separator: "\n").trimmingCharacters(in: .newlines), open: noteOpen))
        }
        flushTable()
        flushText()
        return normalized(out)
    }

    /// Siempre hay un bloque de texto al principio y al final para poder escribir antes y después.
    static func normalized(_ segs: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for s in segs {
            if case .text(_, let t) = s, case .text(let id, let prev)? = out.last {
                out[out.count - 1] = .text(id: id, prev + "\n" + t)
            } else {
                out.append(s)
            }
        }
        if out.first?.isText != true { out.insert(.text(id: UUID(), ""), at: 0) }
        if out.last?.isText != true { out.append(.text(id: UUID(), "")) }
        return out
    }

    static func escape(_ c: String) -> String {
        c.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func serialize(_ segs: [Segment]) -> String {
        var parts: [String] = []
        for (index, s) in segs.enumerated() {
            switch s {
            case .text(_, let t):
                let trimmed = t.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
                // Una línea vacía entre dos bloques (un hueco dejado a propósito) se conserva.
                else if index > 0, index < segs.count - 1 { parts.append("") }
            case .table(_, let rows):
                guard let head = rows.first else { continue }
                var lines = ["| " + head.map(escape).joined(separator: " | ") + " |",
                             "|" + head.map { _ in " --- " }.joined(separator: "|") + "|"]
                for r in rows.dropFirst() { lines.append("| " + r.map(escape).joined(separator: " | ") + " |") }
                parts.append(lines.joined(separator: "\n"))
            case .code(_, let lang, let text):
                parts.append("```" + lang + "\n" + text + "\n```")
            case .database(_, let id):
                parts.append("<!-- base:\(id) -->")
            case .widget(_, let kind):
                parts.append("<!-- widget:\(kind) -->")
            case .link(_, let name, let target):
                // Varios enlaces seguidos quedan juntos, sin línea en blanco entre ellos.
                let line = linkLine(name, target)
                if let last = parts.last, last.components(separatedBy: "\n").last?.hasPrefix("<!-- enlace:") == true { parts[parts.count - 1] = last + "\n" + line }
                else { parts.append(line) }
            case .row(_, let items):
                parts.append(rowStart + "\n\n" + serialize(items) + "\n\n" + rowEnd)
            case .box(_, let title, let items):
                let clean = title.replacingOccurrences(of: "-->", with: "").replacingOccurrences(of: "\n", with: " ")
                parts.append(boxStart + " " + clean + " -->" + (items.isEmpty ? "" : "\n\n" + serialize(items)) + "\n\n" + boxEnd)
            case .note(_, let kind, let head, let text, let open):
                let clean = head.replacingOccurrences(of: "-->", with: "").replacingOccurrences(of: "\n", with: " ")
                let body = text.trimmingCharacters(in: .newlines)
                parts.append("<!-- \(kind)\(open && kind == "desplegable" ? " abierto" : ""): \(clean) -->" + (body.isEmpty ? "" : "\n" + body) + "\n" + noteEnd(kind))
            case .pageLink(_, let id):
                // Varias subpáginas seguidas quedan juntas, sin línea en blanco entre ellas.
                if let last = parts.last, last.hasPrefix("<!-- pagina:") { parts[parts.count - 1] = last + "\n<!-- pagina:\(id) -->" }
                else { parts.append("<!-- pagina:\(id) -->") }
            }
        }
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Vista de la página por bloques

struct PageBlocks: View {
    @ObservedObject var doc: PageDoc
    /// Página bloqueada: se lee y se navega, pero no se edita.
    var locked = false
    @EnvironmentObject var model: AppModel
    @State private var segments: [Segment] = []
    @State private var loadedToken = -1
    /// Ancho de la columna de texto. Los bloques empiezan un margen antes (sitio del «+» y la flecha)
    /// y las tablas pueden seguir a la derecha hasta el borde de la ventana.
    @Environment(\.pageColumn) private var column

    // MARK: Bloques, filas y cubos

    static let space = "bloques"
    private enum Zone { case left, right, above, below, inside }
    private enum Place { case top, row, box }
    @State private var frames: [UUID: CGRect] = [:]
    @State private var dragId: UUID?
    @State private var target: UUID?
    @State private var zone: Zone = .below
    /// La página de la barra lateral sobre la que está lo que se arrastra (para llevarlo a ella).
    @State private var sideTarget: String?

    private func addAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top ? { addLine(after: id) } : nil }
    private func besideAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top && !locked ? { beside(id) } : nil }
    private func leaveAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top ? nil : { leave(id) } }
    private func wrapAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .box || locked ? nil : { wrap(id) } }
    private func leaveTitle(_ place: Place) -> String { place == .box ? "Sacar del cubo" : "Sacar de la fila" }

    /// Un bloque suelto (todo lo que no es texto ni cubo) con su «+», su flecha y su menú. Vale suelto, en una fila o en un cubo.
    @ViewBuilder
    private func leaf(_ seg: Segment, _ place: Place) -> some View {
        switch seg {
        case .table(let id, let rows):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Eliminar tabla", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box) {
                SimpleTable(rows: rows, onChange: { update(id, .table(id: id, $0)) }, onRemove: { remove(id) })
            }
        case .database(let id, let dbId):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Archivar la base de datos", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id); model.setArchived(dbId, true) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box,
                        onMove: locked ? nil : { doc.flush(); model.moving = MoveRequest(id: dbId) },
                        onDuplicate: locked ? nil : { doc.flush(); model.duplicate(dbId) }) {
                InlineDatabase(dbId: dbId, onRemove: { remove(id) })
            }
        case .code(let id, let lang, let text):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Eliminar bloque de código", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box) {
                CodeBlock(lang: lang, text: text, editable: !locked) { newLang, newText in
                    update(id, .code(id: id, lang: newLang, text: newText))
                }
            }
        case .pageLink(let id, let pageId):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Quitar el enlace (la página no se borra)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box,
                        onArchive: locked ? nil : {
                            remove(id)
                            model.setArchived(String(pageId.split(separator: " ").first ?? ""), true)
                        },
                        dots: true,
                        onColor: locked ? nil : { name in
                            let page = String(pageId.split(separator: " ").first ?? "")
                            update(id, .pageLink(id: id, name.map { page + " " + $0 } ?? page))
                            Journal.log("Página: cambia el color de una subpágina")
                        },
                        onMove: locked ? nil : { doc.flush(); model.moving = MoveRequest(id: String(pageId.split(separator: " ").first ?? "")) },
                        onDuplicate: locked ? nil : { doc.flush(); model.duplicate(String(pageId.split(separator: " ").first ?? "")) }) {
                PageLinkRow(pageId: pageId)
                    .environment(\.blockDragId, id.uuidString)
            }
        case .widget(let id, let kind):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Quitar este bloque de la página", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box) {
                PageWidget(kind: kind, doc: doc, locked: locked)
                    .environment(\.blockDragId, id.uuidString)
            }
        case .link(let id, let name, let target):
            // Un enlace no lleva asa: se coge de cualquier parte, y su menú está en el botón derecho.
            AccessTile(item: ProjectAccess(id: id.uuidString, name: name, target: target), locked: locked, onRemove: { remove(id) },
                       menu: place == .top
                           ? [("Meter en un cubo", { wrap(id) }), ("Poner al lado del bloque de arriba", { beside(id) })]
                           : [(leaveTitle(place), { leave(id) })])
                .environment(\.blockDragId, id.uuidString)
                .frame(maxWidth: place == .top ? 150 : .infinity, alignment: .leading)
                .padding(.leading, place == .top ? 36 : 0)
        case .note(let id, let kind, let head, let text, let open):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: kind == "destacado" ? "Eliminar el destacado" : "Eliminar el desplegable",
                        onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place)) {
                NoteBlock(kind: kind, head: head, text: text, open: open, editable: !locked) { newHead, newText, newOpen in
                    update(id, .note(id: id, kind: kind, head: newHead, text: newText, open: newOpen))
                }
            }
        case .text, .row, .box:
            EmptyView()
        }
    }

    /// Lo de dentro de un cubo, en trozos: los enlaces seguidos van juntos en rejilla; lo demás, cada cosa en su línea.
    private func chunks(_ items: [Segment]) -> [[Segment]] {
        var out: [[Segment]] = []
        for item in items {
            if item.isLink, let last = out.last, last.first?.isLink == true { out[out.count - 1].append(item) } else { out.append([item]) }
        }
        return out
    }

    /// Cualquier bloque: un cubo (con lo que lleva dentro) o un bloque suelto.
    @ViewBuilder
    private func chrome(_ seg: Segment, _ place: Place) -> some View {
        if case .box(let id, let title, let items) = seg {
        BlockChrome(onAdd: addAction(id, place), deleteTitle: "Deshacer el cubo (lo de dentro se queda en la página)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                    onDelete: { unbox(id) },
                    dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place)) {
            ProjectBlock(key: "cubo-" + doc.id + "-" + title, title: title, note: items.isEmpty ? "" : "\(items.count)",
                         onRename: locked ? nil : { rename(id, $0) }) {
                if !locked {
                    boxMenu(id)
                    Button { unbox(id) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help("Quitar el cubo: lo de dentro se queda en la página, en este sitio")
                }
            } content: {
                if items.isEmpty {
                    Text("Cubo vacío. Añade cosas con «Añadir» o arrastra bloques aquí dentro.").font(.callout).foregroundStyle(.tertiary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(chunks(items), id: \.first?.id) { chunk in
                            if chunk.first?.isLink == true {
                                AdaptiveGrid(minimum: 110, spacing: 8) {
                                    ForEach(chunk) { item in placed(item.id, leaf(item, .box)) }
                                }
                            } else {
                                ForEach(chunk) { item in
                                    placed(item.id, leaf(item, .box)).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
            .environment(\.blockDragId, id.uuidString)
        }
        } else {
            leaf(seg, place)
        }
    }

    /// «Añadir» de un cubo: crear algo dentro o meter una subpágina que ya existe.
    private func boxMenu(_ id: UUID) -> some View {
        Menu {
            Button("Página nueva") { addToBox(id, .page) }
            Button("Tablero") { addToBox(id, .board) }
            Button("Base de datos") { addToBox(id, .database) }
            Button("Cuentas") { addToBox(id, .budget) }
            Button("Pizarra") { addToBox(id, .whiteboard) }
            Button("Tabla") { addToBox(id, .table) }
            Divider()
            Button("Carpeta o archivo…") { addToBox(id, .folder) }
            Button("Programa…") { addToBox(id, .app) }
            Button("Enlace web…") { addToBox(id, .web) }
            Divider()
            Button("Editado hace poco") { addToBox(id, .recent) }
            let kids = doc.children.filter { !$0.archived }
            if !kids.isEmpty {
                Divider()
                Menu("Meter una subpágina") {
                    ForEach(kids) { kid in Button(kid.displayTitle) { addExisting(kid, to: id) } }
                }
            }
        } label: { Label("Añadir", systemImage: "plus") }
        .menuStyle(.borderlessButton).fixedSize()
    }

    /// Lo que cada bloque necesita para dejarse llevar: dónde está, la marca de destino y seguir al puntero.
    private func placed<V: View>(_ id: UUID, _ view: V) -> some View {
        view
            .background(GeometryReader { geo in
                Color.clear.preference(key: BlockFrames.self, value: [id: geo.frame(in: .named(Self.space))])
            })
            .overlay { dropMark(id) }
            .opacity(dragId == id ? 0.35 : 1)
    }

    /// La marca verde que dice dónde caería lo que se lleva en la mano: una raya en un borde, o el cubo entero.
    @ViewBuilder
    private func dropMark(_ id: UUID) -> some View {
        if dragId != nil, target == id {
            if zone == .inside {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green, lineWidth: 2.5).allowsHitTesting(false)
            } else {
                let side = zone == .left || zone == .right
                let edge: Alignment = zone == .left ? .leading : zone == .right ? .trailing : zone == .above ? .top : .bottom
                // Un velo verde en la mitad donde caerá, y la raya en su borde: se ve de un vistazo.
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 8).fill(Theme.green.opacity(0.12))
                        .frame(width: side ? geo.size.width / 2 : nil, height: side ? nil : geo.size.height / 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
                }
                .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 3).fill(Theme.green)
                    .frame(width: side ? 5 : nil, height: side ? nil : 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
                    .offset(x: zone == .left ? -5 : zone == .right ? 5 : 0, y: zone == .above ? -5 : zone == .below ? 5 : 0)
                    .allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(segments) { seg in
                switch seg {
                case .text(let id, let t):
                    MarkdownEditor(
                        text: Binding(get: { t }, set: { update(id, .text(id: id, $0)) }),
                        reloadToken: 0,
                        resolveImage: { [weak store = model.store] path in store?.resolve(markdownPath: path) },
                        saveImage: { [weak store = model.store] data, name in try? store?.saveAttachment(data: data, name: name) },
                        onInsertBlock: { kind, location in insert(kind, in: id, at: location) },
                        onMoveOut: { line, direction in moveOut(line, from: id, direction: direction) },
                        editable: !locked,
                        compactWhenEmpty: segments.count > 1 && segments.first?.id == id,
                        // Un hueco vacío entre dos bloques se quita borrando. El primero y el último se quedan:
                        // son el sitio para escribir antes y después.
                        onDeleteEmpty: (segments.first?.id == id || segments.last?.id == id) ? nil : { remove(id) },
                        onDropFiles: { urls in linkFiles(urls, after: id) }
                    )
                    .frame(maxWidth: column + MarkdownTextView.gutter * 2, alignment: .leading)
                    .id(id)
                case .table(let id, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 6)
                        .padding(.leading, MarkdownTextView.gutter - 40 - TableGridView.marginX)
                        .disabled(locked)
                case .database(let id, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 8)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                        .disabled(locked)
                case .code(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 6)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .pageLink(let id, _):
                    placed(id, chrome(seg, .top))
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .link(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .note(let id, _, _, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 4)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .widget(let id, _), .box(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 5)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .row(_, let items):
                    // Varios bloques en la misma fila, a partes iguales: cada uno tiene su sitio y no se pisan.
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(items) { item in
                            placed(item.id, chrome(item, .row))
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.leading, MarkdownTextView.gutter - 40)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                }
            }
        }
        // Carpetas, archivos o programas arrastrados desde el Finder se quedan como enlaces: dentro del cubo
        // sobre el que caigan, o junto al bloque más cercano.
        .dropDestination(for: URL.self) { urls, location in
            let files = urls.filter(\.isFileURL)
            guard !locked, !files.isEmpty else { return false }
            linkFiles(files, at: location)
            return true
        }
        // Dónde empiezan los bloques dentro de la ventana: con eso, el punto del arrastre se pasa a coordenadas de
        // la ventana (para la etiqueta y para saber si está sobre la barra lateral).
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { BlockGhost.shared.origin = geo.frame(in: .global).origin }
                .onChange(of: geo.frame(in: .global).origin) { _, now in BlockGhost.shared.origin = now }
        })
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(BlockFrames.self) { frames = $0 }
        .environment(\.blockDrag, locked ? nil : BlockDrag(changed: dragChanged, ended: dragEnded))
        .onAppear { reload() }
        .onChange(of: doc.reloadToken) { reload() }
    }

    // MARK: Arrastrar

    /// Busca un bloque esté donde esté: suelto, en una fila o en un cubo.
    private static func find(_ id: UUID, in list: [Segment]) -> Segment? {
        for seg in list {
            if seg.id == id { return seg }
            switch seg {
            case .row(_, let items), .box(_, _, let items):
                if let got = find(id, in: items) { return got }
            default: break
            }
        }
        return nil
    }

    /// Cómo se llama lo que se arrastra, para la etiqueta que sigue al puntero.
    private func ghostLabel(_ seg: Segment) -> (String, String) {
        switch seg {
        case .box(_, let title, let items): return ("\(title) · \(items.count)", "shippingbox")
        case .link(_, let name, _): return (name, "link")
        case .pageLink(_, let ref): return (model.byId[String(ref.split(separator: " ").first ?? "")]?.displayTitle ?? "Página", "doc")
        case .database(_, let dbId): return (model.byId[dbId]?.displayTitle ?? "Base de datos", "tablecells")
        case .table: return ("Tabla", "tablecells")
        case .code: return ("Código", "chevron.left.forwardslash.chevron.right")
        case .note(_, let kind, let head, _, _): return (kind == "destacado" ? "Destacado" : (head.isEmpty ? "Desplegable" : head), kind == "destacado" ? "lightbulb" : "chevron.right.square")
        case .widget: return ("Editado hace poco", "clock")
        default: return ("Bloque", "square.on.square")
        }
    }

    private func dragChanged(_ key: String, _ value: DragGesture.Value) {
        dragMoved(key, to: value.location)
    }

    private func dragMoved(_ key: String, to point: CGPoint) {
        guard let id = UUID(uuidString: key), let moving = Self.find(id, in: segments) else { return }
        let ghost = BlockGhost.shared
        if dragId != id {
            dragId = id
            (ghost.label, ghost.symbol) = ghostLabel(moving)
            Journal.log("Página: empieza a arrastrar «\(ghost.label)»")
            // Cerca del borde de arriba o de abajo, la página se desplaza sola; lo arrastrado sigue bajo el puntero.
            DragAutoScroll.shared.start { dy in
                guard let last = BlockGhost.shared.local else { return }
                dragMoved(key, to: CGPoint(x: last.x, y: last.y + dy))
            }
        }
        ghost.local = point
        let global = CGPoint(x: point.x + ghost.origin.x, y: point.y + ghost.origin.y)
        ghost.point = global
        // Sobre una página de la barra lateral: al soltar, el bloque se va a esa página.
        if let side = SidebarTargets.shared.hit(global), canSend(moving, to: side) {
            if sideTarget != side {
                sideTarget = side
                model.drag.dropTarget = SidebarDrop(id: side, zone: .inside)
                ghost.hint = "Llevar a «\(model.byId[side]?.displayTitle ?? "")»"
            }
            if target != nil { target = nil }
            return
        } else if SidebarTargets.shared.hitsRoot(global), Self.children(in: moving).count == 1, !moving.isBox {
            // Debajo de la última página de la barra lateral: una subpágina o base de datos sale arriba del todo.
            if sideTarget != "" {
                sideTarget = ""
                model.drag.dropTarget = nil
                ghost.hint = "Sacar arriba del todo"
            }
            if target != nil { target = nil }
            return
        } else if sideTarget != nil {
            sideTarget = nil
            model.drag.dropTarget = nil
            ghost.hint = nil
        }
        // Lo que lleva dentro el propio cubo que se arrastra no cuenta como destino.
        var own: Set<UUID> = [id]
        if case .box(_, _, let items) = moving { own.formUnion(items.map(\.id)) }
        var now: Zone
        var hitKey: UUID
        var hint: String? = nil
        // Lo que está dentro de algún cubo.
        var inner: Set<UUID> = []
        func collect(_ list: [Segment]) {
            for seg in list {
                if case .box(_, _, let items) = seg { inner.formUnion(items.map(\.id)) }
                if case .row(_, let items) = seg { collect(items) }
            }
        }
        collect(segments)
        // Dentro de un cubo las cosas van en lista (los enlaces, en rejilla): respecto a una de ellas solo hay
        // «antes» o «después», según a qué mitad apunte el puntero.
        func beside(_ item: Segment, _ r: CGRect) -> Zone {
            item.isLink ? (point.x < r.midX ? .left : .right) : (point.y < r.midY ? .above : .below)
        }
        // De todo lo que hay bajo el puntero, lo más pequeño: lo de dentro de un cubo antes que el cubo.
        // Si lo que se lleva es un cubo, lo de dentro de los demás no cuenta: un cubo no entra en otro, y así
        // la marca de destino sale siempre en el cubo entero, no en algo de su interior.
        let hits = frames.filter { !own.contains($0.key) && $0.value.contains(point) && !(moving.isBox && inner.contains($0.key)) }
        if let hit = hits.min(by: { $0.value.width * $0.value.height < $1.value.width * $1.value.height }) {
            let r = hit.value
            let fx = (point.x - r.minX) / max(1, r.width)
            let fy = (point.y - r.minY) / max(1, r.height)
            let found = Self.find(hit.key, in: segments)
            hitKey = hit.key
            if case .pageLink(_, let ref)? = found, fy > 0.22, fy < 0.78, point.x - r.minX > 30,
               canSend(moving, to: String(ref.split(separator: " ").first ?? "")) {
                // Sobre una subpágina, por el centro: el bloque se mete dentro de esa página (como en Notion).
                // Por su borde de arriba o de abajo sigue siendo «encima» o «debajo».
                now = .inside
                hint = "Meter en «\(model.byId[String(ref.split(separator: " ").first ?? "")]?.displayTitle ?? "")»"
            } else if moving.isPlain, inner.contains(hit.key), let found {
                now = beside(found, r)
            } else if moving.isPlain, case .box(_, _, let items)? = found {
                // Un bloque sobre un cubo: pegado a un borde, al lado del cubo; por dentro, dentro.
                now = fx < 0.08 ? .left : (fx > 0.92 ? .right : (point.y - r.minY < 8 ? .above : (r.maxY - point.y < 8 ? .below : .inside)))
                if now == .inside {
                    // …y dentro, en el sitio al que se apunta: junto a lo que quede más cerca del puntero
                    // (aunque el puntero esté en un hueco entre dos cosas, en la cabecera o en el margen).
                    let others = items.filter { !own.contains($0.id) }.compactMap { item in frames[item.id].map { (item, $0) } }
                    func far(_ r: CGRect) -> CGFloat {
                        let dx = max(r.minX - point.x, 0, point.x - r.maxX), dy = max(r.minY - point.y, 0, point.y - r.maxY)
                        return dx * dx + dy * dy
                    }
                    if let near = others.min(by: { far($0.1) < far($1.1) }) {
                        hitKey = near.0.id
                        now = beside(near.0, near.1)
                    }
                }
            } else if moving.isBox, found?.isBox == true {
                // Un cubo sobre otro: la franja de arriba y la de abajo lo ponen encima o debajo; el resto, al lado
                // (la mitad izquierda o la derecha). Así ponerlos juntos, que es lo más habitual, no pide puntería.
                let edge = min(26, r.height * 0.28)
                now = point.y - r.minY < edge ? .above : (r.maxY - point.y < edge ? .below : (fx < 0.5 ? .left : .right))
            } else {
                // Entre bloques sueltos lo normal es cambiar el orden: encima o debajo. «Al lado» solo si se
                // apunta de verdad a un borde (una franja corta, no una quinta parte de un bloque ancho).
                let band = min(56, r.width * 0.2)
                now = point.x - r.minX < band ? .left : (r.maxX - point.x < band ? .right : (fy < 0.5 ? .above : .below))
            }
        } else {
            // En un hueco (texto, márgenes): va encima o debajo del bloque suelto más cercano. Así siempre hay destino
            // y las cosas se pueden sacar de un cubo soltándolas fuera.
            func gap(_ r: CGRect) -> CGFloat { point.y < r.minY ? r.minY - point.y : (point.y > r.maxY ? point.y - r.maxY : 0) }
            guard let near = frames.filter({ !own.contains($0.key) && !inner.contains($0.key) }).min(by: { gap($0.value) < gap($1.value) }) else {
                if target != nil { target = nil }
                return
            }
            hitKey = near.key
            now = point.y < near.value.midY ? .above : .below
        }
        if target != hitKey || zone != now { target = hitKey; zone = now }
        if ghost.hint != hint { ghost.hint = hint }
    }

    private enum Dropped { case placed, around, no }

    /// Coloca `moved` respecto a `target`. «around» quiere decir que hay que ponerlo antes o después del contenedor.
    private static func drop(_ moved: Segment, on target: UUID, _ zone: Zone, in list: inout [Segment], _ place: Place) -> Dropped {
        for i in list.indices {
            if list[i].id == target {
                switch zone {
                case .inside:
                    guard case .box(let bid, let title, let items) = list[i], moved.isPlain else { return .no }
                    list[i] = .box(id: bid, title: title, items + [moved])
                    return .placed
                case .left, .right:
                    switch place {
                    case .top:
                        list[i] = .row(id: UUID(), zone == .left ? [moved, list[i]] : [list[i], moved])
                    case .row:
                        guard list.count < 3 else { return .no }
                        list.insert(moved, at: zone == .left ? i : i + 1)
                    case .box:
                        // Dentro de un cubo las cosas van una debajo de otra.
                        guard moved.isPlain else { return .around }
                        list.insert(moved, at: zone == .left ? i : i + 1)
                    }
                    return .placed
                case .above, .below:
                    switch place {
                    case .top:
                        list.insert(moved, at: zone == .above ? i : i + 1)
                        return .placed
                    case .row:
                        return .around
                    case .box:
                        guard moved.isPlain else { return .around }
                        list.insert(moved, at: zone == .above ? i : i + 1)
                        return .placed
                    }
                }
            }
            var result = Dropped.no
            switch list[i] {
            case .row(let rid, var items):
                result = drop(moved, on: target, zone, in: &items, .row)
                if result == .placed { list[i] = .row(id: rid, items) }
            case .box(let bid, let title, var items):
                result = drop(moved, on: target, zone, in: &items, .box)
                if result == .placed { list[i] = .box(id: bid, title: title, items) }
            default:
                continue
            }
            if result == .placed { return .placed }
            if result == .around {
                // Solo arriba del todo hay sitio «antes o después»; más adentro se sigue subiendo.
                guard place == .top else { return .around }
                list.insert(moved, at: zone == .above || zone == .left ? i : i + 1)
                return .placed
            }
        }
        return .no
    }

    /// Las subpáginas y bases de datos que van dentro de un bloque (él mismo, o lo que lleve un cubo o una fila).
    private static func children(in seg: Segment) -> [String] {
        switch seg {
        case .pageLink(_, let ref): return [String(ref.split(separator: " ").first ?? "")]
        case .database(_, let id): return [id]
        case .row(_, let items), .box(_, _, let items): return items.flatMap { children(in: $0) }
        default: return []
        }
    }

    /// ¿Se puede llevar este bloque a esa página? No a sí misma, ni a una base de datos, ni dentro de algo suyo.
    private func canSend(_ seg: Segment, to page: String) -> Bool {
        guard page != doc.id, let host = model.byId[page], !host.isDatabase, !host.isWhiteboard, !host.isLocked else { return false }
        return Self.children(in: seg).allSatisfy { $0 != page && !model.isDescendant(page, of: $0) }
    }

    /// Lleva un bloque a otra página: sale de esta y aparece al final de aquella.
    private func send(_ id: UUID, to page: String) {
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        Journal.log("Página: lleva «\(ghostLabel(moved).0)» " + (page.isEmpty ? "arriba del todo" : "a otra página de la barra lateral"))
        withAnimation(.snappy(duration: 0.2)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
        doc.flush()
        if page.isEmpty {
            // Arriba del todo: deja de colgar de ninguna página.
            for child in Self.children(in: moved) { model.move(child, into: nil) }
        } else {
            model.send(markdown: Segments.serialize([moved]), adopting: Self.children(in: moved), to: page)
        }
    }

    private func dragEnded(_ key: String) {
        DragAutoScroll.shared.stop()
        if let side = sideTarget, let id = UUID(uuidString: key) {
            sideTarget = nil
            model.drag.dropTarget = nil
            BlockGhost.shared.hint = nil
            BlockGhost.shared.point = nil
            withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
            send(id, to: side)
            return
        }
        defer {
            BlockGhost.shared.point = nil
            withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
        }
        if let p = BlockGhost.shared.point, SidebarTargets.shared.visible.contains(p) {
            let t = SidebarTargets.shared
            Journal.log("Página: suelta sobre la barra lateral sin página debajo (puntero \(Int(p.x)),\(Int(p.y)); barra \(Int(t.visible.minX))-\(Int(t.visible.maxX)) × \(Int(t.visible.minY))-\(Int(t.visible.maxY)); filas \(t.rows.count); origen \(Int(t.origin.y)))")
        }
        guard let id = UUID(uuidString: key), let target, target != id else {
            Journal.log("Página: suelta lo que arrastraba sin destino (no estaba sobre otro bloque)")
            return
        }
        // Soltado dentro de una subpágina: se va a esa página.
        if zone == .inside, case .pageLink(_, let ref)? = Self.find(target, in: segments) {
            send(id, to: String(ref.split(separator: " ").first ?? ""))
            return
        }
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        // Al sacar el bloque su fila puede haberse deshecho: el destino se busca ya sobre la lista limpia.
        list = Self.tidy(list)
        guard Self.drop(moved, on: target, zone, in: &list, .top) == .placed else {
            Journal.log("Página: ahí no cabe (una fila admite tres como mucho, y un cubo no va dentro de otro)")
            return
        }
        let how = zone == .inside ? "dentro de" : zone == .left ? "a la izquierda de" : zone == .right ? "a la derecha de" : zone == .above ? "encima de" : "debajo de"
        let over = Self.find(target, in: segments).map { ghostLabel($0).0 } ?? "?"
        Journal.log("Página: deja «\(ghostLabel(moved).0)» \(how) «\(over)»")
        withAnimation(.snappy(duration: 0.22)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
    }

    /// Saca un bloque de donde esté (suelto, en una fila o en un cubo) y lo devuelve.
    private static func take(_ id: UUID, from list: inout [Segment]) -> Segment? {
        for i in list.indices {
            if list[i].id == id { return list.remove(at: i) }
            switch list[i] {
            case .row(let rid, var items):
                if let got = take(id, from: &items) { list[i] = .row(id: rid, items); return got }
            case .box(let bid, let title, var items):
                if let got = take(id, from: &items) { list[i] = .box(id: bid, title: title, items); return got }
            default:
                break
            }
        }
        return nil
    }

    /// Cambia un bloque por otros, esté donde esté. Devuelve si lo encontró.
    @discardableResult
    private static func swap(_ id: UUID, in list: inout [Segment], _ change: (Segment) -> [Segment]) -> Bool {
        for i in list.indices {
            if list[i].id == id {
                list.replaceSubrange(i...i, with: change(list[i]))
                return true
            }
            switch list[i] {
            case .row(let rid, var items):
                if swap(id, in: &items, change) { list[i] = .row(id: rid, items); return true }
            case .box(let bid, let title, var items):
                if swap(id, in: &items, change) { list[i] = .box(id: bid, title: title, items); return true }
            default:
                break
            }
        }
        return false
    }

    /// Una fila que se queda con un solo bloque deja de ser fila; vacía, desaparece.
    private static func tidy(_ list: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for seg in list {
            if case .row(_, let items) = seg, items.count < 2 { out.append(contentsOf: items) } else { out.append(seg) }
        }
        return out
    }

    private func apply(_ list: [Segment]) {
        withAnimation(.snappy(duration: 0.22)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
    }

    // MARK: Soltar cosas del Finder

    private func links(for urls: [URL]) -> [Segment] {
        Journal.log("Página: se sueltan del Finder " + urls.map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))
        return urls.map { .link(id: UUID(), name: $0.deletingPathExtension().lastPathComponent, target: $0.path) }
    }

    /// Soltadas sobre un trozo de texto: los enlaces van justo debajo de él.
    private func linkFiles(_ urls: [URL], after textId: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == textId }) else { return }
        var list = segments
        list.insert(contentsOf: links(for: urls), at: i + 1)
        apply(list)
    }

    /// Soltadas sobre un bloque: dentro del cubo si es un cubo; si no, debajo del bloque más cercano.
    private func linkFiles(_ urls: [URL], at point: CGPoint) {
        let made = links(for: urls)
        var list = segments
        let hits = frames.filter { $0.value.contains(point) }
        if let box = hits.first(where: { Self.find($0.key, in: segments)?.isBox == true }) {
            Self.swap(box.key, in: &list) { seg in
                if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + made)] }
                return [seg]
            }
        } else {
            let top = Set(segments.map(\.id))
            func gap(_ r: CGRect) -> CGFloat { point.y < r.minY ? r.minY - point.y : (point.y > r.maxY ? point.y - r.maxY : 0) }
            if let near = frames.filter({ top.contains($0.key) }).min(by: { gap($0.value) < gap($1.value) }),
               let i = list.firstIndex(where: { $0.id == near.key }) {
                list.insert(contentsOf: made, at: point.y < near.value.midY ? i : i + 1)
            } else {
                list.append(contentsOf: made)
            }
        }
        apply(list)
    }

    /// Menú «Poner al lado del bloque de arriba»: lo mismo que arrastrarlo a su derecha.
    private func beside(_ id: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        var j = i - 1
        // El texto vacío que haya en medio no cuenta.
        while j >= 0, case .text(_, let t) = segments[j], t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { j -= 1 }
        guard j >= 0, !segments[j].isText else {
            Journal.log("Página: «poner al lado» sin bloque encima (lo de arriba es texto)")
            return
        }
        var list = segments
        let moved = list[i]
        if case .row(let rid, let items) = list[j] {
            guard items.count < 3 else { return }
            list[j] = .row(id: rid, items + [moved])
        } else {
            list[j] = .row(id: UUID(), [list[j], moved])
        }
        list.removeSubrange((j + 1)...i)
        Journal.log("Página: pone un bloque al lado del de arriba")
        apply(list)
    }

    /// Saca un bloque de su fila o de su cubo y lo deja justo debajo.
    private func leave(_ id: UUID) {
        guard let r = segments.firstIndex(where: { $0.id != id && Self.find(id, in: [$0]) != nil }) else { return }
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        list.insert(moved, at: r + 1)
        Journal.log("Página: saca un bloque de su fila o de su cubo")
        apply(list)
    }

    /// Menú «Meter en un cubo»: envuelve el bloque en un cubo nuevo, en el mismo sitio.
    private func wrap(_ id: UUID) {
        var list = segments
        guard Self.swap(id, in: &list, { [.box(id: UUID(), title: "Cubo", [$0])] }) else { return }
        Journal.log("Página: mete un bloque en un cubo nuevo")
        apply(list)
    }

    /// Deshace un cubo: lo que tenía dentro se queda en la página, en su sitio.
    private func unbox(_ id: UUID) {
        var list = segments
        // Si el cubo está en una fila, lo de dentro sale debajo de la fila (en una fila no caben todos).
        if let r = list.firstIndex(where: { if case .row(_, let items) = $0 { return items.contains { $0.id == id } }; return false }),
           case .box(_, _, let items)? = Self.take(id, from: &list) {
            list.insert(contentsOf: items, at: min(r + 1, list.count))
        } else {
            Self.swap(id, in: &list) { seg in
                if case .box(_, _, let items) = seg { return items }
                return [seg]
            }
        }
        Journal.log("Página: deshace un cubo")
        apply(list)
    }

    private func rename(_ id: UUID, _ title: String) {
        var list = segments
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, _, let items) = seg { return [.box(id: bid, title: clean.isEmpty ? "Cubo" : clean, items)] }
            return [seg]
        }
        segments = list
        commit()
    }

    private func addToBox(_ id: UUID, _ kind: EmbedKind) {
        let blocks = makeBlocks(kind)
        guard !blocks.isEmpty else { return }
        var list = segments
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + blocks)] }
            return [seg]
        }
        Journal.log("Página: añade algo dentro de un cubo")
        apply(list)
        model.refresh()
    }

    /// Mete en un cubo una subpágina que ya existe: si ya estaba puesta en la página, se mueve; si no, se pone.
    private func addExisting(_ page: PageMeta, to id: UUID) {
        var list = segments
        func placedId(_ segs: [Segment]) -> UUID? {
            for seg in segs {
                switch seg {
                case .pageLink(let sid, let pid) where pid.split(separator: " ").first.map(String.init) == page.id: return sid
                case .database(let sid, let dbId) where dbId == page.id: return sid
                case .row(_, let items), .box(_, _, let items):
                    if let got = placedId(items) { return got }
                default: break
                }
            }
            return nil
        }
        var block: Segment = page.isDatabase ? .database(id: UUID(), page.id) : .pageLink(id: UUID(), page.id)
        if let old = placedId(list), let taken = Self.take(old, from: &list) { block = taken }
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + [block])] }
            return [seg]
        }
        Journal.log("Página: mete «\(page.displayTitle)» en un cubo")
        apply(list)
    }

    private func reload() {
        guard loadedToken != doc.reloadToken || segments.isEmpty else { return }
        loadedToken = doc.reloadToken
        segments = Segments.parse(doc.content)
    }

    private func commit() {
        doc.setContent(Segments.serialize(segments))
    }

    private func update(_ id: UUID, _ new: Segment) {
        guard let old = Self.find(id, in: segments), old != new else { return }
        var list = segments
        Self.swap(id, in: &list) { _ in [new] }
        segments = list
        commit()
    }

    /// Abre una línea vacía justo debajo de un bloque, para escribir ahí o dejar un hueco.
    private func addLine(after id: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        if segments.indices.contains(i + 1), case .text(_, let t) = segments[i + 1] {
            // Ya hay texto debajo: la línea nueva se abre al principio de ese texto (si ya está vacío, es esa).
            if !t.isEmpty { segments[i + 1] = .text(id: UUID(), "\n" + t) }
        } else {
            segments.insert(.text(id: UUID(), ""), at: i + 1)
        }
        commit()
    }

    private func remove(_ id: UUID) {
        var list = segments
        _ = Self.take(id, from: &list)
        segments = Segments.normalized(Self.tidy(list))
        commit()
    }

    /// Sube o baja un bloque (tabla o base de datos) una línea de texto, como en Notion.
    private func shift(_ id: UUID, _ delta: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard segments.indices.contains(j), case .text(let tid, let t) = segments[j] else { return }
        var ls = t.components(separatedBy: "\n")
        while ls.count > 1, (delta < 0 ? ls.last : ls.first)?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            if delta < 0 { ls.removeLast() } else { ls.removeFirst() }
        }
        guard !(ls.count == 1 && ls[0].trimmingCharacters(in: .whitespaces).isEmpty) else {
            // No hay texto que saltar: se cruza con el bloque siguiente
            if segments.indices.contains(j + delta) { segments.swapAt(i, j + delta); segments = Segments.normalized(segments); commit() }
            return
        }
        let moved = delta < 0 ? ls.removeLast() : ls.removeFirst()
        segments[j] = .text(id: tid, ls.joined(separator: "\n"))
        // la línea saltada va al otro lado del bloque
        let other = i - delta
        if segments.indices.contains(other), case .text(let oid, let ot) = segments[other] {
            segments[other] = .text(id: oid, delta < 0 ? moved + "\n" + ot : ot + "\n" + moved)
        } else {
            segments.insert(.text(id: UUID(), moved), at: delta < 0 ? i + 1 : i)
        }
        segments = Segments.normalized(segments)
        commit()
    }

    /// Una línea que se ha arrastrado fuera de su trozo de texto: pasa al texto que hay al otro lado del bloque.
    private func moveOut(_ line: String, from id: UUID, direction: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        var j = i + direction
        while segments.indices.contains(j), !segments[j].isText { j += direction }
        if segments.indices.contains(j), case .text(_, let t) = segments[j] {
            let empty = t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Identificador nuevo: así ese trozo se vuelve a pintar con la línea dentro.
            segments[j] = .text(id: UUID(), empty ? line : (direction > 0 ? line + "\n" + t : t + "\n" + line))
        } else if case .text(_, let t) = segments[i], !segments.indices.contains(i + direction) {
            // No hay nada más allá en esa dirección: la línea se queda en este mismo texto, al final (o al principio).
            let empty = t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            segments[i] = .text(id: UUID(), empty ? line : (direction > 0 ? t + "\n" + line : line + "\n" + t))
        } else {
            segments.insert(.text(id: UUID(), line), at: direction > 0 ? segments.count : 0)
        }
        commit()
    }

    /// Los bloques que se han pedido. Casi siempre es uno; al elegir carpetas o programas pueden ser varios.
    private func makeBlocks(_ kind: EmbedKind) -> [Segment] {
        switch kind {
        case .folder, .app:
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.prompt = "Enlazar"
            if kind == .app {
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                panel.allowedContentTypes = [.application]
                panel.canChooseDirectories = false
                panel.message = "Elige los programas que quieres tener a mano en esta página."
            } else {
                panel.canChooseDirectories = true
                panel.canChooseFiles = true
                panel.message = "Elige carpetas o archivos. Se enlazan, no se copian."
            }
            guard panel.runModal() == .OK else { return [] }
            Journal.log("Página: enlaza " + panel.urls.map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))
            return panel.urls.map { .link(id: UUID(), name: $0.deletingPathExtension().lastPathComponent, target: $0.path) }
        case .web:
            let alert = NSAlert()
            alert.messageText = "Enlace web"
            alert.informativeText = "Escribe la dirección. Si quieres, ponle un nombre delante, separado por una coma: «GitHub, github.com/usuario»."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "zerolore.com"
            alert.accessoryView = field
            alert.addButton(withTitle: "Añadir")
            alert.addButton(withTitle: "Cancelar")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return [] }
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
            var name = "", address = typed
            if let comma = typed.lastIndex(of: ","), typed[typed.index(after: comma)...].contains(".") {
                name = String(typed[..<comma]).trimmingCharacters(in: .whitespaces)
                address = String(typed[typed.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
            }
            guard let url = LinkStore.normalized(address) else { return [] }
            Journal.log("Página: enlaza la web «\(url.absoluteString)»")
            return [.link(id: UUID(), name: name.isEmpty ? LinkStore.shortHost(url.absoluteString) : name, target: url.absoluteString)]
        default:
            return makeBlock(kind).map { [$0] } ?? []
        }
    }

    /// Crea el bloque que se ha pedido (y la página o base de datos que lleve detrás).
    private func makeBlock(_ kind: EmbedKind) -> Segment? {
        switch kind {
        case .folder, .app, .web:
            return nil
        case .table:
            return .table(id: UUID(), [["Columna 1", "Columna 2", "Columna 3"], ["", "", ""], ["", "", ""]])
        case .database:
            guard let store = model.store, let db = try? store.create(title: "Base de datos", parent: doc.id, database: true) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .budget:
            guard let store = model.store,
                  let db = try? store.create(title: "Cuentas", parent: doc.id, database: true, icon: "💶", schema: budgetSchema(), view: budgetView) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .board:
            guard let store = model.store,
                  let db = try? store.create(title: "Tablero", parent: doc.id, database: true, icon: "✅", schema: tasksSchema(), view: tasksView) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .whiteboard:
            guard let store = model.store, let made = try? store.create(title: "Pizarra", parent: doc.id, icon: "🎨"),
                  let page = try? store.update(made.meta.id, { $0.meta.type = "pizarra"; $0.meta.wide = true }) else { return nil }
            return .pageLink(id: UUID(), page.meta.id)
        case .page:
            guard let store = model.store, let page = try? store.create(parent: doc.id) else { return nil }
            return .pageLink(id: UUID(), page.meta.id)
        case .recent:
            return .widget(id: UUID(), "recientes")
        case .box:
            return .box(id: UUID(), title: "Cubo", [])
        case .toggle:
            return .note(id: UUID(), kind: "desplegable", head: "", text: "", open: true)
        case .callout:
            return .note(id: UUID(), kind: "destacado", head: "💡 | gray", text: "", open: true)
        case .code:
            return .code(id: UUID(), lang: "", text: "")
        }
    }

    private func insert(_ kind: EmbedKind, in textId: UUID, at location: Int) {
        guard let i = segments.firstIndex(where: { $0.id == textId }), case .text(_, let t) = segments[i] else { return }
        let ns = t as NSString
        let loc = min(max(0, location), ns.length)
        let before = ns.substring(to: loc).trimmingCharacters(in: .newlines)
        let after = ns.substring(from: loc).trimmingCharacters(in: .newlines)
        let made = makeBlocks(kind)
        guard !made.isEmpty else { return }
        var pieces: [Segment] = made
        if !before.isEmpty { pieces.insert(.text(id: UUID(), before), at: 0) }
        if !after.isEmpty { pieces.append(.text(id: UUID(), after)) }
        segments.replaceSubrange(i...i, with: pieces)
        segments = Segments.normalized(segments)
        commit()
        model.refresh()
    }
}

/// Un menú que se abre donde está el ratón, para los sitios donde un botón de menú estorbaría (las asas).
final class PopMenu: NSObject {
    struct Item {
        let title: String
        let symbol: String
        let action: () -> Void
        /// Con hijos, la entrada abre un submenú.
        var children: [Item] = []
    }
    private static var current: PopMenu?
    private var actions: [() -> Void] = []

    /// `nil` es una raya separadora.
    static func show(_ items: [Item?]) {
        let holder = PopMenu()
        let menu = NSMenu()
        func make(_ item: Item) -> NSMenuItem {
            let line = NSMenuItem(title: item.title, action: item.children.isEmpty ? #selector(pick(_:)) : nil, keyEquivalent: "")
            line.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            if item.children.isEmpty {
                line.target = holder
                line.tag = holder.actions.count
                holder.actions.append(item.action)
            } else {
                let sub = NSMenu()
                item.children.forEach { sub.addItem(make($0)) }
                line.submenu = sub
            }
            return line
        }
        for item in items {
            guard let item else { menu.addItem(.separator()); continue }
            menu.addItem(make(item))
        }
        current = holder
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}

/// Desplaza la página sola mientras se arrastra algo y el puntero se acerca al borde de arriba o de abajo
/// (o lo pasa). Cuanto más cerca del borde, más deprisa.
final class DragAutoScroll {
    static let shared = DragAutoScroll()
    private var timer: Timer?
    private weak var scroll: NSScrollView?
    private var moved: ((CGFloat) -> Void)?
    private let edge: CGFloat = 90
    private let top: CGFloat = 26

    /// `moved` recibe cuánto se ha desplazado el contenido (positivo: hacia abajo), para recolocar lo arrastrado.
    func start(_ moved: @escaping (CGFloat) -> Void) {
        stop()
        self.moved = moved
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        scroll = nil
        moved = nil
    }

    /// La zona con desplazamiento vertical que hay bajo el puntero (la de la página, no la de una tabla ancha).
    private func find(in window: NSWindow, at p: CGPoint) -> NSScrollView? {
        var view = window.contentView?.hitTest(p)
        while let v = view {
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentView.bounds.height + 1 { return s }
            view = v.superview
        }
        return nil
    }

    private func tick() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let p = window.mouseLocationOutsideOfEventStream
        if scroll == nil { scroll = find(in: window, at: p) }
        guard let scroll, let doc = scroll.documentView else { return }
        let clip = scroll.contentView
        let frame = scroll.convert(scroll.bounds, to: nil)   // en la ventana: y crece hacia arriba
        var speed: CGFloat = 0
        guard p.x >= frame.minX, p.x <= frame.maxX else { return }
        if p.y > frame.maxY - edge { speed = -min(1, (p.y - (frame.maxY - edge)) / edge) }
        else if p.y < frame.minY + edge { speed = min(1, ((frame.minY + edge) - p.y) / edge) }
        guard speed != 0 else { return }
        let step = speed * top                                // positivo: se ve más abajo del contenido
        let limit = max(0, doc.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        let before = origin.y
        origin.y = min(limit, max(0, origin.y + (doc.isFlipped ? step : -step)))
        guard origin.y != before else { return }
        clip.setBoundsOrigin(origin)
        scroll.reflectScrolledClipView(clip)
        moved?(doc.isFlipped ? origin.y - before : before - origin.y)
    }
}

/// Lo que se lleva en la mano al arrastrar: una etiqueta que sigue al puntero. Va aparte para que mover el ratón
/// solo repinte la etiqueta, no la página entera.
final class BlockGhost: ObservableObject {
    static let shared = BlockGhost()
    /// Dónde va el puntero, en la ventana (para pintar la etiqueta).
    @Published var point: CGPoint?
    /// Lo mismo, en el espacio de los bloques de la página (para saber sobre cuál está).
    var local: CGPoint?
    /// Dónde empieza el espacio de los bloques dentro de la ventana.
    var origin: CGPoint = .zero
    /// Qué pasará al soltar, cuando no es evidente (sobre la barra lateral).
    @Published var hint: String?
    var label = ""
    var symbol = "square.on.square"
}

struct BlockGhostView: View {
    @ObservedObject private var ghost = BlockGhost.shared

    var body: some View {
        if let p = ghost.point {
            GeometryReader { geo in
            VStack(alignment: .leading, spacing: 2) {
                Label(ghost.label, systemImage: ghost.symbol)
                if let hint = ghost.hint { Text(hint).font(.caption).foregroundStyle(Theme.green) }
            }
                .font(.callout.weight(.medium)).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green.opacity(0.7), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                .fixedSize()
                .offset(x: p.x - geo.frame(in: .global).minX + 12, y: p.y - geo.frame(in: .global).minY + 10)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Dónde está cada bloque que se puede arrastrar, para saber sobre cuál se suelta otro.
struct BlockFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Lo que un bloque necesita para dejarse arrastrar.
struct BlockDrag {
    let changed: (String, DragGesture.Value) -> Void
    let ended: (String) -> Void
}

private struct BlockDragKey: EnvironmentKey { static let defaultValue: BlockDrag? = nil }
private struct BlockDragIdKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var blockDrag: BlockDrag? {
        get { self[BlockDragKey.self] }
        set { self[BlockDragKey.self] = newValue }
    }
    /// El identificador con el que se arrastra el bloque que contiene esta vista.
    var blockDragId: String? {
        get { self[BlockDragIdKey.self] }
        set { self[BlockDragIdKey.self] = newValue }
    }
}

// MARK: - Asa ⋮⋮ de los bloques (tablas y bases de datos)

struct BlockChrome<Content: View>: View {
    /// Añade una línea vacía debajo del bloque (el «+», como en las líneas de texto).
    var onAdd: (() -> Void)? = nil
    let deleteTitle: String
    let onUp: () -> Void
    let onDown: () -> Void
    let onDelete: () -> Void
    /// Con qué nombre se arrastra este bloque (su identificador).
    var dragId: String? = nil
    /// «Poner al lado del bloque de arriba».
    var onBeside: (() -> Void)? = nil
    /// Dentro de una fila: «Sacar de la fila» (y entonces no hay subir/bajar).
    var onLeaveRow: (() -> Void)? = nil
    var leaveTitle = "Sacar de la fila"
    /// «Meter en un cubo».
    var onWrap: (() -> Void)? = nil
    /// Sin «+» ni asa (dentro de un cubo): el menú sale con el botón derecho.
    var bare = false
    /// Además de quitar el bloque de la página, eliminar lo que enlaza (una subpágina): va al Archivo.
    var onArchive: (() -> Void)? = nil
    /// Una línea suelta (una subpágina): además del asa, lleva los tres puntos y el botón derecho.
    var dots = false
    /// «Color»: pinta el fondo del bloque (nil: sin color).
    var onColor: ((String?) -> Void)? = nil
    /// «Mover a…»: llevar lo que enlaza (una subpágina, una base de datos) a otra página.
    var onMove: (() -> Void)? = nil
    /// «Duplicar» lo que enlaza.
    var onDuplicate: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content
    @State private var hover = false
    @Environment(\.blockDrag) private var drag

    private func showMenu() {
        var items: [PopMenu.Item?] = []
        if let onLeaveRow {
            items.append(.init(title: leaveTitle, symbol: "rectangle.split.2x1.slash", action: onLeaveRow))
        } else {
            items.append(.init(title: "Subir", symbol: "arrow.up", action: onUp))
            items.append(.init(title: "Bajar", symbol: "arrow.down", action: onDown))
            if let onBeside { items.append(.init(title: "Poner al lado del bloque de arriba", symbol: "rectangle.split.2x1", action: onBeside)) }
        }
        if let onWrap { items.append(.init(title: "Meter en un cubo", symbol: "shippingbox", action: onWrap)) }
        if let onMove { items.append(.init(title: "Mover a…", symbol: "arrow.turn.up.right", action: onMove)) }
        if let onDuplicate { items.append(.init(title: "Duplicar", symbol: "plus.square.on.square", action: onDuplicate)) }
        if let onColor {
            let colors = [PopMenu.Item(title: "Sin color", symbol: "circle.slash", action: { onColor(nil) })]
                + PageTint.names.map { name, label in PopMenu.Item(title: label, symbol: "circle.fill", action: { onColor(name) }) }
            items.append(.init(title: "Color", symbol: "paintpalette", action: {}, children: colors))
        }
        items.append(nil)
        // Una subpágina se archiva (nada de «quitar el enlace»); lo demás se quita de la página.
        if let onArchive { items.append(.init(title: "Archivar la página", symbol: "archivebox", action: onArchive)) }
        else { items.append(.init(title: deleteTitle, symbol: "trash", action: onDelete)) }
        PopMenu.show(items)
    }

    @ViewBuilder
    private var menuItems: some View {
        if let onLeaveRow {
            Button(leaveTitle) { onLeaveRow() }
        } else if !bare {
            Button("Subir") { onUp() }
            Button("Bajar") { onDown() }
            if let onBeside { Button("Poner al lado del bloque de arriba") { onBeside() } }
        }
        if let onWrap { Button("Meter en un cubo") { onWrap() } }
        if let onMove { Button("Mover a…") { onMove() } }
        if let onDuplicate { Button("Duplicar") { onDuplicate() } }
        if let onColor {
            Menu("Color") {
                Button("Sin color") { onColor(nil) }
                Divider()
                ForEach(PageTint.names, id: \.0) { name, label in Button(label) { onColor(name) } }
            }
        }
        Divider()
        if let onArchive { Button("Archivar la página") { onArchive() } }
        else { Button(deleteTitle, role: .destructive) { onDelete() } }
    }

    var body: some View {
        if bare {
            content()
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.05 : 0)).padding(-3))
                // Los tres puntos: el mismo menú que el botón derecho, para quien no lo tenga a mano.
                .overlay(alignment: .topTrailing) {
                    if hover {
                        Button { showMenu() } label: {
                            Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 22, height: 18)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .help("Opciones")
                    }
                }
                .onHover { hover = $0 }
                .contextMenu { menuItems }
        } else {
            full
        }
    }

    private var full: some View {
        HStack(alignment: .top, spacing: 4) {
            Button { onAdd?() } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .frame(width: 12, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover && onAdd != nil ? 1 : 0)
            .allowsHitTesting(onAdd != nil)
            .help("Añadir una línea debajo")
            // El asa: se arrastra para mover el bloque; pulsada sin mover, enseña su menú.
            BlockArrow().fill(Theme.green.opacity(0.85)).frame(width: 9, height: 12)
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
                .opacity(hover ? 1 : 0)
                .help("Arrastra para mover el bloque. Pulsa para ver su menú")
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(PageBlocks.space))
                    .onChanged { if let dragId { drag?.changed(dragId, $0) } }
                    .onEnded { _ in if let dragId { drag?.ended(dragId) } })
                .onTapGesture { showMenu() }
            content()
                .overlay(alignment: .trailing) {
                    if dots, hover {
                        Button { showMenu() } label: {
                            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 26, height: 22)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 4)
                        .help("Opciones")
                    }
                }
                .contextMenu { if dots { menuItems } }
        }
        .onHover { hover = $0 }
    }
}

/// Un desplegable (título que esconde su texto) o un destacado (aviso con icono y color de fondo).
struct NoteBlock: View {
    let kind: String
    let head: String
    let text: String
    let open: Bool
    let editable: Bool
    /// Cabecera, texto y si está abierto.
    let onChange: (String, String, Bool) -> Void
    @EnvironmentObject var model: AppModel

    static let icons = ["💡", "⚠️", "❗", "✅", "📌", "ℹ️", "🎲", "⚔️", "📖", "⭐️"]

    private var icon: String {
        let first = head.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first.isEmpty ? "💡" : first
    }
    private var color: String {
        let parts = head.split(separator: "|")
        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "gray"
        return SimpleTable.colors.contains(name) ? name : "gray"
    }

    private var editor: some View {
        MarkdownEditor(
            text: Binding(get: { text }, set: { onChange(head, $0, open) }),
            reloadToken: 0,
            resolveImage: { [weak store = model.store] path in store?.resolve(markdownPath: path) },
            saveImage: { [weak store = model.store] data, name in try? store?.saveAttachment(data: data, name: name) },
            editable: editable
        )
        .padding(.leading, -MarkdownTextView.gutter + 4)
    }

    var body: some View {
        if kind == "destacado" {
            HStack(alignment: .top, spacing: 6) {
                Menu {
                    ForEach(Self.icons, id: \.self) { one in Button(one) { onChange("\(one) | \(color)", text, true) } }
                    Divider()
                    Menu("Color") {
                        ForEach(PageTint.names, id: \.0) { name, label in Button(label) { onChange("\(icon) | \(name)", text, true) } }
                    }
                } label: { Text(icon).font(.system(size: 18)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(!editable)
                .help("Cambiar el icono o el color")
                .padding(.top, 3)
                editor
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(SimpleTable.tint(color).opacity(0.16)))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Button { onChange(head, text, !open) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 22, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Cerrar" : "Abrir")
                    CommitField(initial: head, placeholder: "Desplegable: escribe aquí el título", bold: true) { onChange($0, text, open) }
                        .font(.system(size: MarkdownTextView.bodySize))
                        .disabled(!editable)
                }
                if open { editor.padding(.leading, 26) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// La flechita de los bloques: la misma que señala cada línea de texto.
struct BlockArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + 1, y: rect.minY + 1))
        p.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
        p.closeSubpath()
        return p.strokedPath(StrokeStyle(lineWidth: 2, lineJoin: .round)).union(p)
    }
}

// MARK: - Enlace a una subpágina (como en Notion)

struct PageLinkRow: View {
    /// El id de la página y, opcionalmente, un color de fondo: "abc123 purple".
    let reference: String
    @EnvironmentObject var model: AppModel
    @State private var hover = false
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockDragId) private var dragId

    init(pageId: String) { reference = pageId }

    private var pageId: String { String(reference.split(separator: " ").first ?? "") }

    /// Color de fondo, con los mismos nombres que usa Notion.
    private var tint: Color? {
        guard let name = reference.split(separator: " ").dropFirst().first else { return nil }
        switch name {
        case "gray": return .gray
        case "brown": return .brown
        case "orange": return .orange
        case "yellow": return .yellow
        case "green", "teal": return .green   // Notion llama «teal» a su verde
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "red": return .red
        default: return nil
        }
    }

    var body: some View {
        let meta = model.byId[pageId]
        // No es un botón: así un clic abre la página y arrastrar la mueve, sin que una cosa dispare la otra.
        Group {
            HStack(spacing: 8) {
                if let meta {
                    PageIcon(meta: meta, size: 15)
                    Text(meta.displayTitle)
                        .underline(true, color: Color.primary.opacity(0.25))
                    if meta.archived { Text("archivada").font(.caption).foregroundStyle(.secondary) }
                } else {
                    Image(systemName: "doc.questionmark").foregroundStyle(.secondary)
                    Text("Esta página ya no existe").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: MarkdownTextView.bodySize, weight: .medium))
            .padding(.vertical, 4).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(tint.map { $0.opacity(hover ? 0.3 : 0.2) } ?? Color.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .onTapGesture { if meta != nil { model.route = .page(pageId) } }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(PageBlocks.space))
            .onChanged { if let dragId { drag?.changed(dragId, $0) } }
            .onEnded { _ in if let dragId { drag?.ended(dragId) } })
        .onHover { hover = $0 }
        .padding(.leading, -6)
    }
}

// MARK: - Tabla simple (como la /tabla de Notion)

private struct PageColumnKey: EnvironmentKey { static let defaultValue: CGFloat = 740 }
extension EnvironmentValues {
    var pageColumn: CGFloat {
        get { self[PageColumnKey.self] }
        set { self[PageColumnKey.self] = newValue }
    }
}

struct SimpleTable: View {
    let rows: [[String]]
    let onChange: ([[String]]) -> Void
    let onRemove: () -> Void
    @State private var confirmRemove = false
    @Environment(\.isEnabled) private var enabled

    static let colors = ["gray", "brown", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "red"]
    /// Los colores que se ofrecen en los menús, con su nombre.
    static let palette: [(String, String)] = [("gray", "Gris"), ("brown", "Marrón"), ("orange", "Naranja"), ("yellow", "Amarillo"),
                                              ("green", "Verde"), ("blue", "Azul"), ("purple", "Morado"), ("pink", "Rosa"), ("red", "Rojo")]

    private static let widthMark = try! NSRegularExpression(pattern: #"^\{w:(\d{2,4})\} ?"#)

    /// El ancho fijado para una columna: lo lleva la celda de la primera fila, «{w:140} Nombre».
    static func width(of cell: String) -> CGFloat? {
        guard let m = widthMark.firstMatch(in: cell, range: NSRange(location: 0, length: (cell as NSString).length)) else { return nil }
        return Double((cell as NSString).substring(with: m.range(at: 1))).map { CGFloat($0) }
    }

    /// Los anchos de columna los lleva la primera fila. Si las filas cambian de sitio, se quedan arriba,
    /// en la fila que ahora sea la primera, y no se van con la que se movió.
    static func carryWidths(from old: [[String]], to new: [[String]]) -> [[String]] {
        guard let head = old.first, !new.isEmpty else { return new }
        let widths = head.map { width(of: $0) }
        guard widths.contains(where: { $0 != nil }) else { return new }
        var out = new.map { $0.map(withoutWidth) }
        for c in 0..<min(widths.count, out[0].count) {
            if let w = widths[c] { out[0][c] = "{w:\(Int(w))} " + out[0][c] }
        }
        return out
    }

    private static func withoutWidth(_ cell: String) -> String {
        widthMark.stringByReplacingMatches(in: cell, range: NSRange(location: 0, length: (cell as NSString).length), withTemplate: "")
    }

    /// Recompone una celda con otro color o texto, conservando el ancho de columna que llevara.
    static func compose(from old: String, color: String?, text: String) -> String {
        let mark = width(of: old).map { "{w:\(Int($0))} " } ?? ""
        return mark + (color.map { "{\($0)} " } ?? "") + text
    }

    /// Una celda puede empezar por «{color}» para llevar color de fondo: "{blue} texto".
    static func split(_ raw: String) -> (color: String?, text: String) {
        let cell = withoutWidth(raw)
        guard cell.hasPrefix("{"), let end = cell.firstIndex(of: "}") else { return (nil, cell) }
        var name = String(cell[cell.index(after: cell.startIndex)..<end])
        // También como lo escribe Notion (y los agentes que copian de allí): «{color:gray_bg}», «{blue_background}».
        if name.hasPrefix("color:") { name.removeFirst(6) }
        for tail in ["_background", "_bg"] where name.hasSuffix(tail) { name.removeLast(tail.count) }
        guard colors.contains(name) else { return (nil, cell) }
        return (name, String(cell[cell.index(after: end)...]).trimmingCharacters(in: .whitespaces))
    }

    static func tint(_ name: String) -> Color {
        switch name {
        case "gray": return .gray
        case "brown": return .brown
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "teal": return .green   // Notion llama «teal» a su verde
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        default: return .red
        }
    }

    var body: some View {
        TableGrid(rows: rows, editable: enabled, onChange: onChange, onRemove: { confirmRemove = true })
            .confirmationDialog("¿Quitar esta tabla de la página?", isPresented: $confirmRemove) {
                Button("Quitar tabla", role: .destructive) { onRemove() }
            } message: {
                Text("La versión anterior queda en el historial de la página.")
            }
    }
}

/// La tabla se dibuja de una pieza (no una vista por celda): así una tabla de cientos de celdas no frena la página.
struct TableGrid: NSViewRepresentable {
    let rows: [[String]]
    let editable: Bool
    let onChange: ([[String]]) -> Void
    let onRemove: () -> Void

    func makeNSView(context: Context) -> PassScrollView {
        let sv = PassScrollView()
        sv.hasHorizontalScroller = true
        sv.hasVerticalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.drawsBackground = false
        sv.verticalScrollElasticity = .none
        let grid = TableGridView()
        sv.documentView = grid
        apply(grid)
        return sv
    }

    func updateNSView(_ sv: PassScrollView, context: Context) {
        if let grid = sv.documentView as? TableGridView { apply(grid) }
    }

    private func apply(_ grid: TableGridView) {
        grid.onChange = onChange
        grid.onRemove = onRemove
        grid.editable = editable
        if grid.rows != rows { grid.rows = rows }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView sv: PassScrollView, context: Context) -> CGSize? {
        guard let grid = sv.documentView as? TableGridView else { return nil }
        let size = grid.contentSize
        guard let proposed = proposal.width, proposed.isFinite else { return CGSize(width: size.width, height: size.height) }
        // Cuando SwiftUI tantea con anchos mínimos, la tabla dice que puede encoger (tiene desplazamiento propio).
        let available = max(proposed, min(size.width, 160))
        // Si no cabe a lo ancho, se deja sitio a la barra de desplazamiento.
        return size.width > available ? CGSize(width: available, height: size.height + 14) : CGSize(width: size.width, height: size.height)
    }
}

private final class ClosureItem: NSMenuItem {
    private var handler: (() -> Void)?
    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        self.handler = handler
        target = self
    }
    @objc private func run() { handler?() }
}

final class TableGridView: NSView, NSTextFieldDelegate {
    var rows: [[String]] = [] { didSet { relayout() } }
    var onChange: (([[String]]) -> Void)?
    var onRemove: (() -> Void)?
    var editable = true

    private var texts: [[NSAttributedString]] = []
    private var tints: [[String?]] = []
    private var colX: [CGFloat] = [0]
    private var rowY: [CGFloat] = [0]
    private var editor: NSTextField?
    private var editing: (r: Int, c: Int)?

    private static let padX: CGFloat = 10
    private static let padY: CGFloat = 9
    private static let fontSize: CGFloat = 14
    /// Renglones holgados dentro de la celda, como en Notion: un texto largo en una columna estrecha se lee bien.
    private static let cellParagraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4.5
        return p
    }()

    /// Margen a la izquierda y arriba para las asas de fila y de columna; a la derecha y abajo, para las barras «+».
    static let marginX: CGFloat = 22
    private static let marginY: CGFloat = 20
    private static let bar: CGFloat = 18
    private var ox: CGFloat { Self.marginX }
    private var oy: CGFloat { Self.marginY }
    private var gridWidth: CGFloat { colX.last ?? 0 }
    private var gridHeight: CGFloat { rowY.last ?? 0 }
    private var hover: (r: Int, c: Int)? { didSet { if hover?.r != oldValue?.r || hover?.c != oldValue?.c { needsDisplay = true } } }
    private var inside = false { didSet { if inside != oldValue { needsDisplay = true } } }
    /// Fila o columna que se está arrastrando, y la línea donde caería.
    private var dragBand: (isRow: Bool, index: Int)?
    private var dropLine: Int?
    /// Por dónde va el puntero mientras se arrastra, y a qué distancia del principio de la fila o columna se cogió.
    private var dragAt: CGFloat = 0
    private var dragGrab: CGFloat = 0
    /// El asa sobre la que está el puntero (para resaltarla): fila, columna o ninguna.
    private var hotHandle: Bool? { didSet { if hotHandle != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    var contentSize: NSSize { NSSize(width: ox + gridWidth + 1 + Self.bar + 4, height: oy + gridHeight + 1 + Self.bar + 4) }

    /// Texto de una celda con su formato: negrita, cursiva y enlaces ya sin los símbolos de Markdown.
    private static func attributed(_ text: String, header: Bool) -> NSAttributedString {
        let base = NSFont.systemFont(ofSize: fontSize, weight: header ? .medium : .regular)
        let out = NSMutableAttributedString(string: text, attributes: [.font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: cellParagraph])
        func strip(_ rx: NSRegularExpression, group: Int, trait: NSFontTraitMask?) {
            for m in rx.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
                let inner = NSMutableAttributedString(attributedString: out.attributedSubstring(from: m.range(at: group)))
                if let trait {
                    inner.enumerateAttribute(.font, in: NSRange(location: 0, length: inner.length)) { value, range, _ in
                        if let f = value as? NSFont { inner.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: trait), range: range) }
                    }
                }
                out.replaceCharacters(in: m.range, with: inner)
            }
        }
        // Texto con color («{{blue|texto}}»), como los resaltados de Notion.
        for m in MarkdownStyler.inlineColor.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
            let name = (out.string as NSString).substring(with: m.range(at: 1))
            let inner = NSMutableAttributedString(attributedString: out.attributedSubstring(from: m.range(at: 3)))
            let whole = NSRange(location: 0, length: inner.length)
            if m.range(at: 2).location != NSNotFound { inner.addAttribute(.backgroundColor, value: MarkdownStyler.washColor(name), range: whole) }
            else { inner.addAttribute(.foregroundColor, value: MarkdownStyler.inkColor(name), range: whole) }
            out.replaceCharacters(in: m.range, with: inner)
        }
        strip(MarkdownStyler.link, group: 1, trait: nil)
        strip(MarkdownStyler.bold, group: 2, trait: .boldFontMask)
        strip(MarkdownStyler.italic, group: 2, trait: .italicFontMask)
        return out
    }

    private func relayout() {
        let cols = rows.map(\.count).max() ?? 0
        texts = []
        tints = []
        for (r, row) in rows.enumerated() {
            var line: [NSAttributedString] = [], colors: [String?] = []
            for c in 0..<cols {
                let parts = SimpleTable.split(c < row.count ? row[c] : "")
                line.append(Self.attributed(parts.text, header: r == 0))
                colors.append(parts.color)
            }
            texts.append(line)
            tints.append(colors)
        }
        // Ancho de cada columna según su contenido, entre un mínimo y un máximo; lo largo salta de línea.
        var widths = [CGFloat](repeating: 80, count: cols)
        for line in texts {
            for (c, t) in line.enumerated() { widths[c] = max(widths[c], min(380, ceil(t.size().width) + Self.padX * 2 + 2)) }
        }
        // Una columna con el ancho fijado (las tablas traídas de Notion) lo respeta; lo largo salta de línea.
        if let head = rows.first {
            for c in 0..<min(cols, head.count) { if let fixed = SimpleTable.width(of: head[c]) { widths[c] = max(48, min(900, fixed)) } }
        }
        colX = [0]
        for w in widths { colX.append(colX[colX.count - 1] + w) }
        rowY = [0]
        for line in texts {
            var h: CGFloat = 37
            for (c, t) in line.enumerated() where t.length > 0 {
                let box = t.boundingRect(with: NSSize(width: widths[c] - Self.padX * 2, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
                h = max(h, ceil(box.height) + Self.padY * 2)
            }
            rowY.append(rowY[rowY.count - 1] + h)
        }
        setFrameSize(contentSize)
        if let e = editing {
            if e.r < texts.count, e.c < cols { editor?.frame = editorFrame(e.r, e.c) } else { cancelEdit() }
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { contentSize }

    private func cellRect(_ r: Int, _ c: Int) -> NSRect {
        NSRect(x: ox + colX[c], y: oy + rowY[r], width: colX[c + 1] - colX[c], height: rowY[r + 1] - rowY[r])
    }

    private func cell(at p: NSPoint) -> (r: Int, c: Int)? {
        let p = NSPoint(x: p.x - ox, y: p.y - oy)
        guard let r = rowY.dropFirst().firstIndex(where: { p.y < $0 }), let c = colX.dropFirst().firstIndex(where: { p.x < $0 }),
              p.x >= 0, p.y >= 0 else { return nil }
        return (r - 1, c - 1)
    }

    override func draw(_ dirty: NSRect) {
        guard let width = colX.last, let height = rowY.last, !texts.isEmpty else { return }
        for r in 0..<texts.count {
            if oy + rowY[r + 1] < dirty.minY || oy + rowY[r] > dirty.maxY { continue }
            for c in 0..<texts[r].count {
                if ox + colX[c + 1] < dirty.minX || ox + colX[c] > dirty.maxX { continue }
                let rect = cellRect(r, c)
                if let name = tints[r][c] {
                    NSColor(SimpleTable.tint(name)).withAlphaComponent(0.24).setFill()
                    rect.fill(using: .sourceOver)
                } else if r == 0 {
                    NSColor.labelColor.withAlphaComponent(0.045).setFill()
                    rect.fill(using: .sourceOver)
                }
                if let e = editing, e.r == r, e.c == c { continue }
                texts[r][c].draw(with: rect.insetBy(dx: Self.padX, dy: Self.padY), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        for x in colX { NSRect(x: ox + x, y: oy, width: 1, height: height).fill(using: .sourceOver) }
        for y in rowY { NSRect(x: ox, y: oy + y, width: width + 1, height: 1).fill(using: .sourceOver) }
        guard editable, inside else { return }
        // Barras «+»: a la derecha añade una columna; abajo, una fila.
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        let right = rightBar, bottom = bottomBar
        NSBezierPath(roundedRect: right, xRadius: 4, yRadius: 4).fill()
        NSBezierPath(roundedRect: bottom, xRadius: 4, yRadius: 4).fill()
        NSColor.secondaryLabelColor.setStroke()
        for box in [right, bottom] {
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: box.midX - 4, y: box.midY)); plus.line(to: NSPoint(x: box.midX + 4, y: box.midY))
            plus.move(to: NSPoint(x: box.midX, y: box.midY - 4)); plus.line(to: NSPoint(x: box.midX, y: box.midY + 4))
            plus.lineWidth = 1.4
            plus.stroke()
        }
        // Fila o columna que se está moviendo: queda atenuada en su sitio, una copia sigue al puntero
        // y una línea marca dónde caerá (como en Notion).
        if let band = dragBand {
            let rect = band.isRow ? NSRect(x: ox, y: oy + rowY[band.index], width: width, height: rowY[band.index + 1] - rowY[band.index])
                                  : NSRect(x: ox + colX[band.index], y: oy, width: colX[band.index + 1] - colX[band.index], height: height)
            NSColor.windowBackgroundColor.withAlphaComponent(0.55).setFill()
            rect.fill(using: .sourceOver)
            if let line = dropLine {
                Theme.greenNS.setFill()
                if band.isRow, line < rowY.count { NSRect(x: ox, y: oy + rowY[line] - 1, width: width, height: 3).fill() }
                if !band.isRow, line < colX.count { NSRect(x: ox + colX[line] - 1, y: oy, width: 3, height: height).fill() }
            }
            var ghost = rect
            if band.isRow { ghost.origin.y = min(max(oy - 6, dragAt - dragGrab), oy + height - rect.height + 6) }
            else { ghost.origin.x = min(max(ox - 6, dragAt - dragGrab), ox + width - rect.width + 6) }
            let shape = NSBezierPath(roundedRect: ghost, xRadius: 5, yRadius: 5)
            Theme.greenNS.withAlphaComponent(0.2).setFill()
            shape.fill()
            Theme.greenNS.withAlphaComponent(0.9).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }
        // Asas de la fila y la columna bajo el ratón: clic para el menú, arrastrar para mover.
        if let h = hover, h.r < rowY.count - 1, h.c < colX.count - 1 {
            drawHandle(rowHandle(h.r), vertical: true, hot: hotHandle == true || dragBand?.isRow == true)
            drawHandle(columnHandle(h.c), vertical: false, hot: hotHandle == false || dragBand?.isRow == false)
        }
    }

    /// Un asa con sus seis puntitos, como las de Notion.
    private func drawHandle(_ rect: NSRect, vertical: Bool, hot: Bool) {
        NSColor.labelColor.withAlphaComponent(hot ? 0.3 : 0.14).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        NSColor.labelColor.withAlphaComponent(hot ? 0.9 : 0.55).setFill()
        for i in 0..<3 {
            for j in 0..<2 {
                let a = CGFloat(i - 1) * 5, b = CGFloat(j) * 4 - 2
                let center = vertical ? NSPoint(x: rect.midX + b, y: rect.midY + a) : NSPoint(x: rect.midX + a, y: rect.midY + b)
                NSBezierPath(ovalIn: NSRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2)).fill()
            }
        }
    }

    private var rightBar: NSRect { NSRect(x: ox + gridWidth + 4, y: oy, width: Self.bar - 2, height: gridHeight) }
    private var bottomBar: NSRect { NSRect(x: ox, y: oy + gridHeight + 4, width: gridWidth, height: Self.bar - 2) }
    private func rowHandle(_ r: Int) -> NSRect {
        NSRect(x: ox - 17, y: oy + (rowY[r] + rowY[r + 1]) / 2 - 13, width: 13, height: 26)
    }
    private func columnHandle(_ c: Int) -> NSRect {
        NSRect(x: ox + (colX[c] + colX[c + 1]) / 2 - 13, y: oy - 17, width: 26, height: 13)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// La fila y la columna que corresponden a un punto, también en los márgenes (para las asas).
    private func band(at p: NSPoint) -> (r: Int?, c: Int?) {
        let r = rowY.dropFirst().firstIndex(where: { p.y - oy < $0 }).map { $0 - 1 }
        let c = colX.dropFirst().firstIndex(where: { p.x - ox < $0 }).map { $0 - 1 }
        return (p.y >= oy ? r : nil, p.x >= ox ? c : nil)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        inside = bounds.contains(p)
        if let hit = cell(at: p) { hover = hit }
        else {
            // En el margen se mantiene la otra coordenada: así se puede llegar al asa sin que desaparezca.
            let b = band(at: p)
            if let old = hover { hover = (b.r ?? old.r, b.c ?? old.c) }
        }
        // Sobre el margen de las asas, el cursor de «coger» y el asa resaltada.
        let onRow = editable && p.x < ox && p.y >= oy && p.y <= oy + gridHeight
        let onColumn = editable && p.y < oy && p.x >= ox && p.x <= ox + gridWidth
        let hot: Bool? = onRow ? true : (onColumn ? false : nil)
        if hot != hotHandle {
            hotHandle = hot
            (hot == nil ? NSCursor.arrow : NSCursor.openHand).set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        inside = false
        hover = nil
        if hotHandle != nil { hotHandle = nil; NSCursor.arrow.set() }
    }

    /// Mientras se arrastra una fila hacia un borde de la ventana, la página se desliza sola (y la tabla,
    /// de lado, al arrastrar una columna): así se puede llevar una fila a cualquier punto de una tabla larga.
    private func edgeScroll(isRow: Bool, mouseInWindow: NSPoint) -> Bool {
        var scroll: NSScrollView? = enclosingScrollView
        if isRow {
            // El scroll de dentro es el horizontal de la tabla; el de la página es el siguiente hacia arriba.
            var view = scroll?.superview
            scroll = nil
            while let v = view { if let found = v as? NSScrollView { scroll = found; break }; view = v.superview }
        }
        guard let scroll, let doc = scroll.documentView else { return false }
        let clip = scroll.contentView
        let p = clip.convert(mouseInWindow, from: nil)
        let bounds = clip.bounds
        let zone: CGFloat = 60
        var origin = bounds.origin
        if isRow {
            let toTop = clip.isFlipped ? p.y - bounds.minY : bounds.maxY - p.y
            let toBottom = clip.isFlipped ? bounds.maxY - p.y : p.y - bounds.minY
            var step: CGFloat = 0
            if toBottom < zone { step = min(28, (zone - toBottom) * 0.4 + 2) }
            else if toTop < zone { step = -min(28, (zone - toTop) * 0.4 + 2) }
            guard step != 0 else { return false }
            origin.y += clip.isFlipped ? step : -step
            origin.y = min(max(0, origin.y), max(0, doc.frame.height - bounds.height))
        } else {
            var step: CGFloat = 0
            if bounds.maxX - p.x < zone { step = min(28, (zone - (bounds.maxX - p.x)) * 0.4 + 2) }
            else if p.x - bounds.minX < zone { step = -min(28, (zone - (p.x - bounds.minX)) * 0.4 + 2) }
            guard step != 0 else { return false }
            origin.x = min(max(0, origin.x + step), max(0, doc.frame.width - bounds.width))
        }
        guard abs(origin.y - bounds.origin.y) > 0.5 || abs(origin.x - bounds.origin.x) > 0.5 else { return false }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    // MARK: Editar una celda

    private func editorFrame(_ r: Int, _ c: Int) -> NSRect {
        cellRect(r, c).insetBy(dx: Self.padX - 2, dy: Self.padY - 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard editable else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let hit = cell(at: p) { beginEdit(hit.r, hit.c); return }
        if editor != nil { window?.makeFirstResponder(self) }
        let b = band(at: p)
        if rightBar.insetBy(dx: -3, dy: 0).contains(p) { addColumn(); return }
        if bottomBar.insetBy(dx: 0, dy: -3).contains(p) { addRow(); return }
        // Asas: arrastrar mueve la fila o la columna; un clic abre su menú.
        if p.x < ox, let r = b.r, r < rows.count { trackHandle(from: p, isRow: true, index: r) }
        else if p.y < oy, let c = b.c { trackHandle(from: p, isRow: false, index: c) }
    }

    /// El borde (entre filas o entre columnas) más cercano al puntero.
    private func nearestEdge(_ edges: [CGFloat], _ value: CGFloat) -> Int {
        var best = 0
        for (i, edge) in edges.enumerated() where abs(edge - value) < abs(edges[best] - value) { best = i }
        return best
    }

    private func trackHandle(from start: NSPoint, isRow: Bool, index: Int) {
        var dragging = false
        // Cualquier fila se puede mover, también la primera; la que quede arriba hace de cabecera.
        let movable = true
        // Un pulso periódico mantiene vivo el arrastre con el ratón quieto en un borde: la página sigue deslizándose.
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.016)
        defer { NSEvent.stopPeriodicEvents() }
        dragGrab = isRow ? start.y - (oy + rowY[index]) : start.x - (ox + colX[index])
        while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            let inWindow = event.type == .periodic ? (window?.mouseLocationOutsideOfEventStream ?? .zero) : event.locationInWindow
            if event.type == .periodic {
                guard dragging, edgeScroll(isRow: isRow, mouseInWindow: inWindow) else { continue }
            }
            let p = convert(inWindow, from: nil)
            if event.type == .leftMouseUp { break }
            if movable, !dragging, hypot(p.x - start.x, p.y - start.y) > 3 { dragging = true; dragBand = (isRow, index); NSCursor.closedHand.set() }
            if dragging {
                dragAt = isRow ? p.y : p.x
                dropLine = isRow ? nearestEdge(rowY, p.y - oy) : nearestEdge(colX, p.x - ox)
                needsDisplay = true
                displayIfNeeded()
            }
        }
        NSCursor.arrow.set()
        let target = dropLine
        dragBand = nil
        dropLine = nil
        needsDisplay = true
        if dragging {
            let what = isRow ? "fila" : "columna"
            guard let target else { Journal.log("Tabla: arrastra la \(what) \(index + 1) y la suelta sin destino (no había línea de destino)"); return }
            let dest = target > index ? target - 1 : target
            guard dest != index else { Journal.log("Tabla: arrastra la \(what) \(index + 1) y la suelta en su mismo sitio"); return }
            Journal.log("Tabla: mueve la \(what) \(index + 1) al puesto \(dest + 1) (de \(isRow ? rows.count : (rows.first?.count ?? 0)))")
            if isRow {
                var copy = rows
                guard index < copy.count else { return }
                let row = copy.remove(at: index)
                copy.insert(row, at: min(dest, copy.count))
                onChange?(SimpleTable.carryWidths(from: rows, to: copy))
            } else {
                onChange?(rows.map { row in
                    var x = row
                    guard index < x.count else { return x }
                    let cell = x.remove(at: index)
                    x.insert(cell, at: min(dest, x.count))
                    return x
                })
            }
        } else {
            let menu = NSMenu()
            if isRow { rowItems(index, into: menu) } else { columnItems(index, into: menu) }
            guard menu.items.count > 0 else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: start.x, y: start.y + 6), in: self)
        }
    }

    private func addRow() { onChange?(rows + [Array(repeating: "", count: rows.first?.count ?? 1)]) }
    private func addColumn() {
        let n = (rows.first?.count ?? 0) + 1
        onChange?(rows.enumerated().map { i, r in r + [i == 0 ? "Columna \(n)" : ""] })
    }

    private func colorMenu(_ title: String, _ paint: @escaping (String?) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(ClosureItem("Sin color") { paint(nil) })
        for (name, label) in SimpleTable.palette { sub.addItem(ClosureItem(label) { paint(name) }) }
        item.submenu = sub
        return item
    }

    private func rowItems(_ r: Int, into menu: NSMenu) {
        let rows = self.rows
        let cols = rows.first?.count ?? 1
        let change: ([[String]]) -> Void = { [weak self] in self?.onChange?($0) }
        if r > 0 { menu.addItem(ClosureItem("Insertar fila encima") { var c = rows; c.insert(Array(repeating: "", count: cols), at: r); change(c) }) }
        menu.addItem(ClosureItem("Insertar fila debajo") { var c = rows; c.insert(Array(repeating: "", count: cols), at: r + 1); change(c) })
        if r > 0 {
            menu.addItem(ClosureItem("Duplicar fila") { var c = rows; c.insert(rows[r], at: r + 1); change(c) })
            menu.addItem(ClosureItem("Subir fila") { var c = rows; c.swapAt(r, r - 1); change(SimpleTable.carryWidths(from: rows, to: c)) })
            if r < rows.count - 1 { menu.addItem(ClosureItem("Bajar fila") { var c = rows; c.swapAt(r, r + 1); change(c) }) }
        }
        if r == 0, rows.count > 1 {
            menu.addItem(ClosureItem("Bajar fila") { var c = rows; c.swapAt(0, 1); change(SimpleTable.carryWidths(from: rows, to: c)) })
        }
        menu.addItem(colorMenu("Color de la fila") { name in
            var c = rows
            c[r] = c[r].map { SimpleTable.compose(from: $0, color: name, text: SimpleTable.split($0).text) }
            change(c)
        })
        if r > 0 {
            menu.addItem(.separator())
            menu.addItem(ClosureItem("Eliminar fila") { var c = rows; c.remove(at: r); change(c) })
        }
    }

    private func columnItems(_ c: Int, into menu: NSMenu) {
        let rows = self.rows
        let cols = rows.first?.count ?? 1
        let change: ([[String]]) -> Void = { [weak self] in self?.onChange?($0) }
        menu.addItem(ClosureItem("Insertar columna a la izquierda") { change(rows.map { var x = $0; x.insert("", at: min(c, x.count)); return x }) })
        menu.addItem(ClosureItem("Insertar columna a la derecha") { change(rows.map { var x = $0; x.insert("", at: min(c + 1, x.count)); return x }) })
        menu.addItem(ClosureItem("Duplicar columna") { change(rows.map { var x = $0; if c < x.count { x.insert(x[c], at: c + 1) }; return x }) })
        if c > 0 { menu.addItem(ClosureItem("Mover a la izquierda") { change(rows.map { var x = $0; if c < x.count { x.swapAt(c, c - 1) }; return x }) }) }
        if c < cols - 1 { menu.addItem(ClosureItem("Mover a la derecha") { change(rows.map { var x = $0; if c + 1 < x.count { x.swapAt(c, c + 1) }; return x }) }) }
        menu.addItem(colorMenu("Color de la columna") { name in
            change(rows.map { var x = $0; if c < x.count { x[c] = SimpleTable.compose(from: x[c], color: name, text: SimpleTable.split(x[c]).text) }; return x })
        })
        if cols > 1 {
            menu.addItem(.separator())
            menu.addItem(ClosureItem("Eliminar columna") { change(rows.map { var x = $0; if c < x.count { x.remove(at: c) }; return x }) })
        }
    }

    private func beginEdit(_ r: Int, _ c: Int) {
        if editor != nil { window?.makeFirstResponder(self) }   // cierra (y guarda) la celda anterior
        guard r < rows.count else { return }
        let field = NSTextField(string: SimpleTable.split(c < rows[r].count ? rows[r][c] : "").text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: Self.fontSize, weight: r == 0 ? .medium : .regular)
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.delegate = self
        field.frame = editorFrame(r, c)
        addSubview(field)
        editor = field
        editing = (r, c)
        needsDisplay = true
        window?.makeFirstResponder(field)
    }

    override var acceptsFirstResponder: Bool { true }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = editor, obj.object as? NSTextField === field, let e = editing else { return }
        let new = field.stringValue.replacingOccurrences(of: "\n", with: " ")
        cancelEdit()
        guard e.r < rows.count, e.c < rows[e.r].count else { return }
        let parts = SimpleTable.split(rows[e.r][e.c])
        if new != parts.text { set(e.r, e.c, color: parts.color, text: new) }
    }

    private func cancelEdit() {
        let field = editor
        editor = nil
        editing = nil
        field?.delegate = nil
        DispatchQueue.main.async { field?.removeFromSuperview() }
        needsDisplay = true
    }

    private func set(_ r: Int, _ c: Int, color: String?, text: String) {
        var copy = rows
        while copy[r].count <= c { copy[r].append("") }
        copy[r][c] = SimpleTable.compose(from: copy[r][c], color: color, text: text)
        onChange?(copy)
    }

    // MARK: Menú (clic derecho)

    override func menu(for event: NSEvent) -> NSMenu? {
        guard editable, let hit = cell(at: convert(event.locationInWindow, from: nil)), hit.r < rows.count else { return nil }
        let r = hit.r, c = hit.c
        let parts = SimpleTable.split(c < rows[r].count ? rows[r][c] : "")
        let menu = NSMenu()
        menu.addItem(colorMenu("Color de la celda") { [weak self] name in self?.set(r, c, color: name, text: parts.text) })
        menu.addItem(.separator())
        rowItems(r, into: menu)
        menu.addItem(.separator())
        columnItems(c, into: menu)
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Quitar tabla") { [weak self] in self?.onRemove?() })
        return menu
    }
}

// MARK: - Base de datos insertada en una página

struct InlineDatabase: View {
    let dbId: String
    let onRemove: () -> Void
    /// Dentro de un bloque que ya dice lo que es (las tareas de un proyecto): sin título propio ni botón de ampliar.
    var showTitle = true
    var showExpand = false
    /// Si se da, el menú ofrece eliminar la base de datos (al Archivo) en vez de quitarla de la página.
    var onArchive: (() -> Void)? = nil
    @EnvironmentObject var model: AppModel
    @StateObject private var doc = PageDoc()
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if doc.missing {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Text("Esta base de datos ya no existe.").foregroundStyle(.secondary)
                    Button("Quitar") { onRemove() }.buttonStyle(.borderless)
                }
            } else if let page = doc.page {
                if showTitle {
                HStack(spacing: 6) {
                    PageIcon(meta: page.meta, size: 16)
                    CommitField(initial: page.meta.title, placeholder: "Base de datos sin título", bold: true) { t in
                        doc.update { $0.meta.title = t }
                        model.refresh()
                    }
                    .font(.title3)
                    .frame(maxWidth: 360, alignment: .leading)
                    if showExpand {
                        Button { model.route = .page(dbId) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Abrir a pantalla completa")
                    }
                    Spacer()
                }
                }
                DatabaseView(doc: doc, compact: true)
            }
        }
        .contextMenu {
            Button("Abrir a pantalla completa") { model.route = .page(dbId) }
            if let onArchive { Button("Archivar") { onArchive() } }
            else { Button("Quitar de la página") { confirmRemove = true } }
        }
        .confirmationDialog("¿Quitar la base de datos de esta página?", isPresented: $confirmRemove) {
            Button("Quitar de la página") { onRemove() }
        } message: {
            Text("No se borra: sigue como subpágina y puedes abrirla cuando quieras.")
        }
        .onAppear { if let s = model.store { doc.load(s, dbId) } }
        .onReceive(model.diskChanged) { doc.reloadFromDisk() }
    }
}


// MARK: - Bloque de código (como el de Notion: caja propia, con su lenguaje)

struct CodeBlock: View {
    let lang: String
    let text: String
    let editable: Bool
    let onChange: (String, String) -> Void
    @State private var hover = false
    @State private var copied = false

    static let languages = ["Automático", "Texto", "Bash", "C", "C++", "C#", "CSS", "Go", "HTML", "Java", "JavaScript", "JSON", "Kotlin",
                            "Lua", "Markdown", "Nuke", "PHP", "Python", "Ruby", "Rust", "SQL", "Swift", "TypeScript", "XML", "YAML"]

    /// El nombre que se enseña para lo que haya escrito tras las comillas («swift» → «Swift»).
    private var shown: String {
        let clean = lang.trimmingCharacters(in: .whitespaces)
        // Sin lenguaje puesto se adivina; si no está claro, queda como texto.
        if clean.isEmpty { return CodeHighlighter.detectedName(text).map { "Auto · " + $0 } ?? "Automático" }
        if clean.lowercased() == "texto" { return "Texto" }
        return Self.languages.first { $0.lowercased() == clean.lowercased() } ?? clean
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(Self.languages, id: \.self) { name in
                        Button(name) { onChange(name == "Automático" ? "" : name.lowercased(), text) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(shown)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(!editable)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }
                .buttonStyle(.borderless)
                .opacity(hover || copied ? 1 : 0)
            }
            .padding(.horizontal, 12).padding(.top, 8)
            CodeEditor(text: text, lang: lang, editable: editable) { onChange(lang, $0) }
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.09)))
        .onHover { hover = $0 }
    }
}

/// El texto del código: letra de ancho fijo, sin formato, y tan alto como lo que tiene dentro.
struct CodeEditor: NSViewRepresentable {
    let text: String
    let lang: String
    let editable: Bool
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CodeTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let tv = CodeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 40), textContainer: container)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = .zero
        tv.font = CodeTextView.codeFont
        tv.textColor = .labelColor
        tv.insertionPointColor = Theme.greenNS
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.typingAttributes = [.font: CodeTextView.codeFont, .foregroundColor: NSColor.labelColor]
        tv.delegate = context.coordinator
        tv.string = text
        tv.isEditable = editable
        tv.lang = lang
        tv.highlight()
        return tv
    }

    func updateNSView(_ tv: CodeTextView, context: Context) {
        context.coordinator.parent = self
        if tv.isEditable != editable { tv.isEditable = editable }
        // Solo se pisa el texto si viene de fuera (no mientras se escribe aquí).
        var changed = false
        if tv.string != text, tv.window?.firstResponder !== tv { tv.string = text; changed = true }
        if tv.lang != lang { tv.lang = lang; changed = true }
        if changed { tv.highlight() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: CodeTextView, context: Context) -> CGSize? {
        // Cuando preguntan sin un ancho de verdad, se responde con el último ancho conocido: así el texto no se
        // vuelve a componer entero a otro ancho solo para contestar.
        let fallback = tv.lastWidth ?? (tv.bounds.width > 80 ? tv.bounds.width : 600)
        let width = (proposal.width ?? 0) >= 80 && (proposal.width ?? 0) < 20000 ? (proposal.width ?? fallback) : fallback
        return CGSize(width: width, height: tv.height(forWidth: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? CodeTextView else { return }
            tv.invalidateIntrinsicContentSize()
            tv.highlight()
            parent.onChange(tv.string)
        }
    }
}

final class CodeTextView: NSTextView {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    /// El lenguaje del bloque (vacío: se adivina).
    var lang = ""

    /// Vuelve a pintar el código con los colores de su lenguaje.
    func highlight() {
        // Mientras se compone un carácter (acentos, emojis) no se toca el texto.
        guard let storage = textStorage, !hasMarkedText() else { return }
        CodeHighlighter.apply(to: storage, lang: lang)
        typingAttributes = [.font: CodeTextView.codeFont, .foregroundColor: NSColor.labelColor]
    }

    /// El último ancho al que se midió de verdad.
    private(set) var lastWidth: CGFloat?
    /// Altos ya calculados, por ancho. Componer un bloque largo es caro y SwiftUI pregunta muchas veces seguidas.
    private var heights: [Int: CGFloat] = [:]

    override func didChangeText() {
        heights.removeAll()
        super.didChangeText()
    }

    override var string: String {
        get { super.string }
        set { heights.removeAll(); super.string = newValue }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 20 }
        let key = Int(width.rounded())
        if let known = heights[key] { return known }
        if abs(tc.size.width - width) > 0.5 { tc.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height + lm.extraLineFragmentRect.height
        let result = max(18, ceil(used))
        heights[key] = result
        lastWidth = width
        return result
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 80 ? bounds.width : 600))
    }

    // El tabulador mete cuatro espacios, como en cualquier editor de código.
    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }

    // La rueda mueve la página, no este trozo.
    override func scrollWheel(with event: NSEvent) {
        if let sv = enclosingScrollView { sv.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
