import SwiftUI
import AppKit

// El contenido de una página se guarda como un único Markdown, pero en pantalla se trocea en bloques:
// texto (editor), tablas simples (tablas Markdown), bases de datos insertadas (<!-- base:ID -->)
// y enlaces a subpáginas (<!-- pagina:ID -->), que se ven como una fila con su icono y su título.

enum EmbedKind { case table, database, budget, page }

enum Segment: Identifiable, Equatable {
    case text(id: UUID, String)
    case table(id: UUID, [[String]])
    case database(id: UUID, String)
    case pageLink(id: UUID, String)

    var id: UUID {
        switch self {
        case .text(let id, _), .table(let id, _), .database(let id, _), .pageLink(let id, _): return id
        }
    }
    var isText: Bool { if case .text = self { return true }; return false }
}

enum Segments {
    static let dbMarker = try! NSRegularExpression(pattern: #"^<!-- base:([A-Za-z0-9_-]+) -->\s*$"#)

    static let pageMarker = try! NSRegularExpression(pattern: #"^<!-- pagina:([A-Za-z0-9_-]+) -->\s*$"#)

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
        for line in md.components(separatedBy: "\n") {
            if line.hasPrefix("```") { inFence.toggle() }
            if !inFence && isTableLine(line) { table.append(line); continue }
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
        for s in segs {
            switch s {
            case .text(_, let t):
                let trimmed = t.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            case .table(_, let rows):
                guard let head = rows.first else { continue }
                var lines = ["| " + head.map(escape).joined(separator: " | ") + " |",
                             "|" + head.map { _ in " --- " }.joined(separator: "|") + "|"]
                for r in rows.dropFirst() { lines.append("| " + r.map(escape).joined(separator: " | ") + " |") }
                parts.append(lines.joined(separator: "\n"))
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
    @EnvironmentObject var model: AppModel
    @State private var segments: [Segment] = []
    @State private var loadedToken = -1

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
                        onInsertBlock: { kind, location in insert(kind, in: id, at: location) }
                    )
                    .padding(.leading, -MarkdownTextView.gutter)
                    .id(id)
                case .table(let id, let rows):
                    BlockChrome(deleteTitle: "Eliminar tabla", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) }) {
                        SimpleTable(rows: rows, onChange: { update(id, .table(id: id, $0)) }, onRemove: { remove(id) })
                    }
                    .padding(.vertical, 6)
                case .database(let id, let dbId):
                    BlockChrome(deleteTitle: "Eliminar base de datos (va al Archivo)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                                onDelete: { remove(id); model.setArchived(dbId, true) }) {
                        InlineDatabase(dbId: dbId, onRemove: { remove(id) })
                    }
                    .padding(.vertical, 8)
                case .pageLink(let id, let pageId):
                    BlockChrome(deleteTitle: "Quitar el enlace (la página no se borra)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                                onDelete: { remove(id) }) {
                        PageLinkRow(pageId: pageId)
                    }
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
                  let db = try? store.create(title: "Contabilidad", parent: doc.id, database: true, icon: "💶", schema: budgetSchema(), view: budgetView) else { return }
            block = .database(id: UUID(), db.meta.id)
        case .page:
            guard let store = model.store, let page = try? store.create(parent: doc.id) else { return }
            block = .pageLink(id: UUID(), page.meta.id)
        }
        segments.replaceSubrange(i...i, with: [.text(id: UUID(), before), block, .text(id: UUID(), after)])
        segments = Segments.normalized(segments)
        commit()
        model.refresh()
    }
}

// MARK: - Asa ⋮⋮ de los bloques (tablas y bases de datos)

struct BlockChrome<Content: View>: View {
    let deleteTitle: String
    let onUp: () -> Void
    let onDown: () -> Void
    let onDelete: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Menu {
                Button { onUp() } label: { Label("Subir", systemImage: "arrow.up") }
                Button { onDown() } label: { Label("Bajar", systemImage: "arrow.down") }
                Divider()
                Button(role: .destructive) { onDelete() } label: { Label(deleteTitle, systemImage: "trash") }
            } label: {
                Image(systemName: "circle.grid.2x3.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20, height: 24)
            .opacity(hover ? 1 : 0)
            .help("Mover o eliminar")
            content()
        }
        .padding(.leading, -24)
        .onHover { hover = $0 }
    }
}

// MARK: - Enlace a una subpágina (como en Notion)

struct PageLinkRow: View {
    let pageId: String
    @EnvironmentObject var model: AppModel
    @State private var hover = false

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
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .padding(.leading, -6)
    }
}

// MARK: - Tabla simple (como la /tabla de Notion)

struct SimpleTable: View {
    let rows: [[String]]
    let onChange: ([[String]]) -> Void
    let onRemove: () -> Void
    @State private var hoverTable = false
    @State private var confirmRemove = false

    private let line = Color.primary.opacity(0.12)

    var body: some View {
        let cols = rows.first?.count ?? 0
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                HScroll {
                    VStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { r in
                            HStack(spacing: 0) {
                                ForEach(0..<cols, id: \.self) { c in
                                    cell(r, c)
                                        .frame(width: 160, alignment: .leading)
                                        .frame(minHeight: 34)
                                        .background(r == 0 ? Color.primary.opacity(0.045) : Color.clear)
                                        .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
                                }
                            }
                            .overlay(alignment: .bottom) { Rectangle().fill(line).frame(height: 1) }
                        }
                    }
                    .overlay(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
                    .overlay(alignment: .leading) { Rectangle().fill(line).frame(width: 1) }
                }
                Button { addRow() } label: {
                    Image(systemName: "plus").frame(maxWidth: .infinity).frame(height: 20)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .opacity(hoverTable ? 1 : 0)
                .help("Añadir fila")
            }
            Button { addColumn() } label: { Image(systemName: "plus").frame(width: 20, height: 34) }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .opacity(hoverTable ? 1 : 0)
                .help("Añadir columna")
        }
        .onHover { hoverTable = $0 }
        .contextMenu {
            Button("Añadir fila") { addRow() }
            Button("Añadir columna") { addColumn() }
            Divider()
            Button("Quitar tabla", role: .destructive) { confirmRemove = true }
        }
        .confirmationDialog("¿Quitar esta tabla de la página?", isPresented: $confirmRemove) {
            Button("Quitar tabla", role: .destructive) { onRemove() }
        } message: {
            Text("La versión anterior queda en el historial de la página.")
        }
    }

    private func cell(_ r: Int, _ c: Int) -> some View {
        CommitField(initial: rows[r][c], placeholder: "", bold: r == 0) { t in
            var copy = rows
            copy[r][c] = t
            onChange(copy)
        }
        .padding(.horizontal, 8)
        .contextMenu {
            Button("Insertar fila debajo") { var c2 = rows; c2.insert(Array(repeating: "", count: rows[0].count), at: r + 1); onChange(c2) }
            if r > 0 { Button("Eliminar esta fila") { var c2 = rows; c2.remove(at: r); onChange(c2) } }
            Button("Insertar columna a la derecha") { onChange(rows.map { var x = $0; x.insert("", at: c + 1); return x }) }
            if rows[0].count > 1 { Button("Eliminar esta columna") { onChange(rows.map { var x = $0; x.remove(at: c); return x }) } }
        }
    }

    private func addRow() { onChange(rows + [Array(repeating: "", count: rows.first?.count ?? 1)]) }
    private func addColumn() {
        let n = (rows.first?.count ?? 0) + 1
        onChange(rows.enumerated().map { i, r in r + [i == 0 ? "Columna \(n)" : ""] })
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
        .onChange(of: model.revision) { doc.reloadFromDisk() }
    }
}
