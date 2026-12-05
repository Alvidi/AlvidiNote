import SwiftUI
import AppKit

// El contenido de una página se guarda como un único Markdown, pero en pantalla se trocea en bloques:
// texto (editor), tablas simples (tablas Markdown), bases de datos insertadas (<!-- base:ID -->)
// y enlaces a subpáginas (<!-- pagina:ID -->), que se ven como una fila con su icono y su título.

enum EmbedKind { case table, database, budget, page, code }

enum Segment: Identifiable, Equatable {
    case text(id: UUID, String)
    case table(id: UUID, [[String]])
    case database(id: UUID, String)
    case pageLink(id: UUID, String)
    /// Un bloque de código: su lenguaje y su texto. En el archivo es el ```lenguaje … ``` de siempre.
    case code(id: UUID, lang: String, text: String)

    var id: UUID {
        switch self {
        case .text(let id, _), .table(let id, _), .database(let id, _), .pageLink(let id, _): return id
        case .code(let id, _, _): return id
        }
    }
    var isText: Bool { if case .text = self { return true }; return false }
}

enum Segments {
    static let dbMarker = try! NSRegularExpression(pattern: #"^<!-- base:([A-Za-z0-9_-]+) -->\s*$"#)

    static let pageMarker = try! NSRegularExpression(pattern: #"^<!-- pagina:([A-Za-z0-9_-]+(?: [a-z]+)?) -->\s*$"#)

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
        for line in md.components(separatedBy: "\n") {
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
            if !inFence, let m = pageMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushText()
                out.append(.pageLink(id: UUID(), ns.substring(with: m.range(at: 1))))
                continue
            }
            text.append(line)
        }
        if inFence { out.append(.code(id: UUID(), lang: codeLang, text: code.joined(separator: "\n"))) }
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
                        onDeleteEmpty: (segments.first?.id == id || segments.last?.id == id) ? nil : { remove(id) }
                    )
                    .frame(maxWidth: column + MarkdownTextView.gutter * 2, alignment: .leading)
                    .id(id)
                case .table(let id, let rows):
                    BlockChrome(onAdd: { addLine(after: id) }, deleteTitle: "Eliminar tabla", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) }) {
                        SimpleTable(rows: rows, onChange: { update(id, .table(id: id, $0)) }, onRemove: { remove(id) })
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, MarkdownTextView.gutter - 40 - TableGridView.marginX)
                    .disabled(locked)
                case .database(let id, let dbId):
                    BlockChrome(onAdd: { addLine(after: id) }, deleteTitle: "Eliminar base de datos (va al Archivo)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                                onDelete: { remove(id); model.setArchived(dbId, true) }) {
                        InlineDatabase(dbId: dbId, onRemove: { remove(id) })
                    }
                    .padding(.vertical, 8)
                    .padding(.leading, MarkdownTextView.gutter - 40)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                    .disabled(locked)
                case .code(let id, let lang, let text):
                    BlockChrome(onAdd: { addLine(after: id) }, deleteTitle: "Eliminar bloque de código", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) }) {
                        CodeBlock(lang: lang, text: text, editable: !locked) { newLang, newText in
                            update(id, .code(id: id, lang: newLang, text: newText))
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, MarkdownTextView.gutter - 40)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .pageLink(let id, let pageId):
                    BlockChrome(onAdd: { addLine(after: id) }, deleteTitle: "Quitar el enlace (la página no se borra)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                                onDelete: { remove(id) }) {
                        PageLinkRow(pageId: pageId)
                    }
                    .padding(.leading, MarkdownTextView.gutter - 40)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: doc.reloadToken) { reload() }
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
        guard let i = segments.firstIndex(where: { $0.id == id }), segments[i] != new else { return }
        segments[i] = new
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
        segments.removeAll { $0.id == id }
        segments = Segments.normalized(segments)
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

    private func insert(_ kind: EmbedKind, in textId: UUID, at location: Int) {
        guard let i = segments.firstIndex(where: { $0.id == textId }), case .text(_, let t) = segments[i] else { return }
        let ns = t as NSString
        let loc = min(max(0, location), ns.length)
        let before = ns.substring(to: loc).trimmingCharacters(in: .newlines)
        let after = ns.substring(from: loc).trimmingCharacters(in: .newlines)
        let block: Segment
        switch kind {
        case .table:
            block = .table(id: UUID(), [["Columna 1", "Columna 2", "Columna 3"], ["", "", ""], ["", "", ""]])
        case .database:
            guard let store = model.store,
                  let db = try? store.create(title: "Base de datos", parent: doc.id, database: true) else { return }
            block = .database(id: UUID(), db.meta.id)
        case .budget:
            guard let store = model.store,
                  let db = try? store.create(title: "Cuentas", parent: doc.id, database: true, icon: "💶", schema: budgetSchema(), view: budgetView) else { return }
            block = .database(id: UUID(), db.meta.id)
        case .page:
            guard let store = model.store, let page = try? store.create(parent: doc.id) else { return }
            block = .pageLink(id: UUID(), page.meta.id)
        case .code:
            block = .code(id: UUID(), lang: "", text: "")
        }
        var pieces: [Segment] = [block]
        if !before.isEmpty { pieces.insert(.text(id: UUID(), before), at: 0) }
        if !after.isEmpty { pieces.append(.text(id: UUID(), after)) }
        segments.replaceSubrange(i...i, with: pieces)
        segments = Segments.normalized(segments)
        commit()
        model.refresh()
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
    @ViewBuilder var content: () -> Content
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Button { onAdd?() } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .frame(width: 12, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover && onAdd != nil ? 1 : 0)
            .allowsHitTesting(onAdd != nil)
            .help("Añadir una línea debajo")
            Menu {
                Button { onUp() } label: { Label("Subir", systemImage: "arrow.up") }
                Button { onDown() } label: { Label("Bajar", systemImage: "arrow.down") }
                Divider()
                Button(role: .destructive) { onDelete() } label: { Label(deleteTitle, systemImage: "trash") }
            } label: {
                // La zona que se pulsa; la flechita se dibuja debajo, igual que la de las líneas de texto.
                Image(systemName: "circle.grid.2x3.fill").font(.system(size: 11)).foregroundStyle(.clear)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20, height: 24)
            .background(BlockArrow().fill(Theme.green.opacity(0.85)).frame(width: 9, height: 12).allowsHitTesting(false))
            .opacity(hover ? 1 : 0)
            .help("Mover o eliminar")
            content()
        }
        .onHover { hover = $0 }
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
        Button {
            if meta != nil { model.route = .page(pageId) }
        } label: {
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
        .buttonStyle(.plain)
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

    /// Una celda puede empezar por «{color}» para llevar color de fondo: "{blue} texto".
    static func split(_ cell: String) -> (color: String?, text: String) {
        guard cell.hasPrefix("{"), let end = cell.firstIndex(of: "}") else { return (nil, cell) }
        let name = String(cell[cell.index(after: cell.startIndex)..<end])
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

    private static let padX: CGFloat = 8
    private static let padY: CGFloat = 7
    private static let fontSize: CGFloat = 13.5

    /// Margen a la izquierda y arriba para las asas de fila y de columna; a la derecha y abajo, para las barras «+».
    static let marginX: CGFloat = 16
    private static let marginY: CGFloat = 14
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

    override var isFlipped: Bool { true }
    var contentSize: NSSize { NSSize(width: ox + gridWidth + 1 + Self.bar + 4, height: oy + gridHeight + 1 + Self.bar + 4) }

    /// Texto de una celda con su formato: negrita, cursiva y enlaces ya sin los símbolos de Markdown.
    private static func attributed(_ text: String, header: Bool) -> NSAttributedString {
        let base = NSFont.systemFont(ofSize: fontSize, weight: header ? .medium : .regular)
        let out = NSMutableAttributedString(string: text, attributes: [.font: base, .foregroundColor: NSColor.labelColor])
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
        colX = [0]
        for w in widths { colX.append(colX[colX.count - 1] + w) }
        rowY = [0]
        for line in texts {
            var h: CGFloat = 34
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
        // Fila o columna que se está moviendo, y dónde caerá
        if let band = dragBand {
            let rect = band.isRow ? NSRect(x: ox, y: oy + rowY[band.index], width: width, height: rowY[band.index + 1] - rowY[band.index])
                                  : NSRect(x: ox + colX[band.index], y: oy, width: colX[band.index + 1] - colX[band.index], height: height)
            Theme.greenNS.withAlphaComponent(0.16).setFill()
            rect.fill(using: .sourceOver)
            if let line = dropLine {
                Theme.greenNS.setFill()
                if band.isRow, line < rowY.count { NSRect(x: ox, y: oy + rowY[line] - 1, width: width, height: 3).fill() }
                if !band.isRow, line < colX.count { NSRect(x: ox + colX[line] - 1, y: oy, width: 3, height: height).fill() }
            }
        }
        // Asas de la fila y la columna bajo el ratón: clic para el menú, arrastrar para mover.
        if let h = hover, h.r < rowY.count - 1, h.c < colX.count - 1 {
            NSColor.labelColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: rowHandle(h.r), xRadius: 3, yRadius: 3).fill()
            NSBezierPath(roundedRect: columnHandle(h.c), xRadius: 3, yRadius: 3).fill()
        }
    }

    private var rightBar: NSRect { NSRect(x: ox + gridWidth + 4, y: oy, width: Self.bar - 2, height: gridHeight) }
    private var bottomBar: NSRect { NSRect(x: ox, y: oy + gridHeight + 4, width: gridWidth, height: Self.bar - 2) }
    private func rowHandle(_ r: Int) -> NSRect {
        NSRect(x: 4, y: oy + (rowY[r] + rowY[r + 1]) / 2 - 10, width: 7, height: 20)
    }
    private func columnHandle(_ c: Int) -> NSRect {
        NSRect(x: ox + (colX[c] + colX[c + 1]) / 2 - 10, y: 3, width: 20, height: 7)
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
    }

    override func mouseExited(with event: NSEvent) {
        inside = false
        hover = nil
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
        // La primera fila es la cabecera: no se mueve ni se le pone nada delante.
        let movable = !(isRow && index == 0)
        while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseUp { break }
            if movable, !dragging, hypot(p.x - start.x, p.y - start.y) > 3 { dragging = true; dragBand = (isRow, index); NSCursor.closedHand.set() }
            if dragging {
                dropLine = isRow ? max(1, nearestEdge(rowY, p.y - oy)) : nearestEdge(colX, p.x - ox)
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
            guard let target else { return }
            let dest = target > index ? target - 1 : target
            guard dest != index else { return }
            if isRow {
                var copy = rows
                guard index < copy.count else { return }
                let row = copy.remove(at: index)
                copy.insert(row, at: min(dest, copy.count))
                onChange?(copy)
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
            if r > 1 { menu.addItem(ClosureItem("Subir fila") { var c = rows; c.swapAt(r, r - 1); change(c) }) }
            if r < rows.count - 1 { menu.addItem(ClosureItem("Bajar fila") { var c = rows; c.swapAt(r, r + 1); change(c) }) }
        }
        menu.addItem(colorMenu("Color de la fila") { name in
            var c = rows
            c[r] = c[r].map { (name.map { "{\($0)} " } ?? "") + SimpleTable.split($0).text }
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
            change(rows.map { var x = $0; if c < x.count { x[c] = (name.map { "{\($0)} " } ?? "") + SimpleTable.split(x[c]).text }; return x })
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
        copy[r][c] = (color.map { "{\($0)} " } ?? "") + text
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
                HStack(spacing: 6) {
                    PageIcon(meta: page.meta, size: 16)
                    CommitField(initial: page.meta.title, placeholder: "Base de datos sin título", bold: true) { t in
                        doc.update { $0.meta.title = t }
                        model.refresh()
                    }
                    .font(.title3)
                    .frame(maxWidth: 360, alignment: .leading)
                    Button { model.route = .page(dbId) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Abrir a pantalla completa")
                    Spacer()
                }
                DatabaseView(doc: doc, compact: true)
            }
        }
        .contextMenu {
            Button("Abrir a pantalla completa") { model.route = .page(dbId) }
            Button("Quitar de la página") { confirmRemove = true }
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
        let width = (proposal.width ?? 600) >= 80 ? (proposal.width ?? 600) : 600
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

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 20 }
        if abs(tc.size.width - width) > 0.5 { tc.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height + lm.extraLineFragmentRect.height
        return max(18, ceil(used))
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
