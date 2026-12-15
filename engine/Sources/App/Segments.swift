import SwiftUI
import AppKit

// El contenido de una página se guarda como un único Markdown, pero en pantalla se trocea en bloques:
// texto (editor), tablas simples (tablas Markdown), bases de datos insertadas (<!-- base:ID -->)
// y enlaces a subpáginas (<!-- pagina:ID -->), que se ven como una fila con su icono y su título.

enum EmbedKind { case table, database, budget, page, code, board, whiteboard, folder, app, web, recent, box, toggle, callout, week }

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
    /// El nombre de verdad de algo del Mac: el de su carpeta o archivo (a los programas se les quita el «.app»).
    static func realName(ofLocal path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }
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
                let target = ns.substring(with: m.range(at: 2))
                // Una carpeta, archivo o programa del Mac se llama siempre como se llama de verdad: no admite apodos.
                let name = target.hasPrefix("/") ? Self.realName(ofLocal: target) : ns.substring(with: m.range(at: 1))
                out.append(.link(id: UUID(), name: name, target: target))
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
            if case .text(_, let t) = s, case .text(_, let prev)? = out.last {
                // Dos textos que se juntan son un texto nuevo: con otro nombre, la página lo vuelve a montar entero.
                // Con el nombre del primero se quedaba enseñando solo su trozo de antes, aunque guardara los dos.
                out[out.count - 1] = .text(id: UUID(), prev + "\n" + t)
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
