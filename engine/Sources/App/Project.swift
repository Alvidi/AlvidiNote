import SwiftUI
import UniformTypeIdentifiers

// MARK: - Piezas de los bloques de una página: enlaces, el marco de los cubos, lo editado hace poco y lo que
// hay dentro sin colocar
//
// Carpetas, programas y webs se enlazan, no se copian: en `data` solo queda el nombre y dónde está cada cosa.

extension ProjectAccess {
    var isWeb: Bool { target.hasPrefix("http://") || target.hasPrefix("https://") }
    var isApp: Bool { !isWeb && target.hasSuffix(".app") }
    var kind: String { isWeb ? "Web" : isApp ? "Programa" : "Carpeta o archivo" }

    func open() {
        if isWeb { if let url = URL(string: target) { NSWorkspace.shared.open(url) } }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: target)) }
    }

    static func local(_ url: URL) -> ProjectAccess {
        ProjectAccess(name: url.deletingPathExtension().lastPathComponent, target: url.path)
    }
}

/// Los iconos del Finder se piden una vez por ruta.
@MainActor
private enum AccessIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ path: String) -> NSImage {
        if let hit = cache[path] { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 32, height: 32)
        cache[path] = image
        return image
    }
}

/// El marco de un cubo (y de «Editado hace poco»): flecha para encogerlo, título y, a la derecha, sus botones.
struct ProjectBlock<Trailing: View, Content: View>: View {
    let key: String
    let title: String
    var note: String = ""
    /// Si se da, el título se puede cambiar (los cubos).
    var onRename: ((String) -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    /// Los bloques encogidos.
    @AppStorage("proyectoEncogidos") private var raw = ""
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockDragId) private var dragId

    private var collapsed: Bool { raw.split(separator: ",").contains(Substring(key)) }
    private func toggle() {
        var set = Set(raw.split(separator: ",").map(String.init))
        if set.contains(key) { set.remove(key) } else { set.insert(key) }
        raw = set.sorted().joined(separator: ",")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(action: toggle) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.green)
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                        if onRename == nil {
                            Text(title).font(.headline).foregroundStyle(.secondary)
                            if collapsed, !note.isEmpty { Text(note).font(.caption).foregroundStyle(.tertiary) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let onRename {
                    CommitField(initial: title, placeholder: "Cubo", bold: true) { onRename($0) }
                        .font(.headline)
                        .fixedSize()
                        .id(title)
                    if collapsed, !note.isEmpty { Text(note).font(.caption).foregroundStyle(.tertiary) }
                }
                Spacer(minLength: 8)
                if !collapsed { trailing() }
            }
            if !collapsed { content() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Todo lo que no sea un botón o un campo (la cabecera, los márgenes, los huecos) sirve para cogerlo y moverlo.
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(PageBlocks.space))
                .onChanged { if let dragId { drag?.changed(dragId, $0) } }
                .onEnded { _ in if let dragId { drag?.ended(dragId) } }))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
    }
}

/// Un bloque de la app dentro de una página: se pone con «/» y se mueve como cualquier otro bloque.
struct PageWidget: View {
    let kind: String
    @ObservedObject var doc: PageDoc
    let locked: Bool

    init(kind: String, doc: PageDoc, locked: Bool) {
        self.kind = kind
        self.doc = doc
        self.locked = locked
    }

    var body: some View {
        if kind == "recientes" {
            ProjectHome(projectId: doc.id)
        } else {
            Text("Bloque desconocido: \(kind)").font(.callout).foregroundStyle(.tertiary)
        }
    }
}

/// Lo que hay dentro de una página pero no está puesto en su texto (por ejemplo, lo que crea o mueve un agente,
/// o lo creado desde la barra lateral): se enseña para que no quede escondido, y se puede colocar con un botón.
struct UnplacedChildren: View {
    @ObservedObject var doc: PageDoc
    var atTop = false
    var hide: Set<String> = []
    var boxed = false
    @EnvironmentObject var model: AppModel

    private static let marker = try! NSRegularExpression(pattern: #"<!-- (?:pagina|base):([A-Za-z0-9_-]+)"#)

    private var unplaced: [PageMeta] {
        let ns = doc.content as NSString
        var placed: Set<String> = []
        for m in Self.marker.matches(in: doc.content, range: NSRange(location: 0, length: ns.length)) { placed.insert(ns.substring(with: m.range(at: 1))) }
        return doc.children.filter { !$0.archived && !placed.contains($0.id) && !hide.contains($0.id) }
    }

    private func place(_ list: [PageMeta]) {
        guard let store = model.store else { return }
        doc.flush()
        let pages = list.filter { !$0.isDatabase }.map { "<!-- pagina:\($0.id) -->" }.joined(separator: "\n")
        let bases = list.filter(\.isDatabase).map { "<!-- base:\($0.id) -->" }
        let added = ([pages] + bases).filter { !$0.isEmpty }.joined(separator: "\n\n")
        Journal.log("Coloca en la página \(list.count) cosas que estaban dentro sin enlazar")
        let top = atTop
        model.perform {
            try store.update(doc.id) { page in
                let old = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
                page.content = old.isEmpty ? added : (top ? added + "\n\n" + old : old + "\n\n" + added)
            }
        }
    }

    var body: some View {
        let list = unplaced
        if !list.isEmpty, !(model.byId[doc.id]?.isLocked ?? false) {
            // Como en Notion: lo que hay dentro de una página siempre está en ella. Si algo entró sin colocarse
            // (lo creó un agente, o se arrastró en la barra lateral), se coloca solo al final, sin preguntar.
            Color.clear.frame(height: 0)
                .task(id: list.map(\.id)) { place(list) }
        } else if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dentro, sin colocar en la página").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Colocar en la página") { place(list) }.buttonStyle(.borderless)
                }
                ForEach(list) { child in
                    HStack(spacing: 8) {
                        Button { doc.flush(); model.route = .page(child.id) } label: {
                            HStack(spacing: 8) {
                                PageIcon(meta: child, size: 14)
                                Text(child.displayTitle).lineLimit(1)
                                Spacer()
                                Text(relativeDate(child.updated)).font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // Lo que está aquí existe aunque no se vea en la página: se puede eliminar del todo.
                        Button { model.setArchived(child.id, true) } label: {
                            Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Archivar")
                    }
                    .contextMenu {
                        Button("Abrir") { doc.flush(); model.route = .page(child.id) }
                        Button("Colocar en la página") { place([child]) }
                        Divider()
                        Button("Archivar") { model.setArchived(child.id, true) }
                    }
                }
            }
            .padding(boxed ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(boxed ? 0.04 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(boxed ? 0.08 : 0)))
        }
    }
}

struct AccessTile: View {
    let item: ProjectAccess
    let locked: Bool
    let onRemove: () -> Void
    /// Acciones de más para su menú del botón derecho.
    var menu: [(String, () -> Void)] = []
    @State private var hover = false
    @State private var missing = false
    @EnvironmentObject var store: LinkStore
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockDragId) private var dragId

    /// El mismo enlace, como los de la sección Enlaces: así lleva el mismo icono (el de la web o el del Finder).
    private var link: LinkItem {
        if item.isWeb {
            let host = URL(string: item.target)?.host ?? item.target
            return LinkItem(id: "pagina-" + host.replacingOccurrences(of: "/", with: "-"), title: item.name, url: item.target)
        }
        return LinkItem(id: "local-" + item.target, title: item.name, url: URL(fileURLWithPath: item.target).absoluteString)
    }

    private var subtitle: String {
        if missing { return "No está en este Mac" }
        return item.isWeb ? LinkStore.shortHost(item.target) : link.whereText
    }

    var body: some View {
        let _ = store.iconRevision
        // Igual que un enlace de Inicio: icono, nombre y dónde está. No es un botón: un clic lo abre y arrastrarlo
        // lo mueve, sin que una cosa dispare la otra.
        VStack(spacing: 8) {
            LinkIcon(link: link, size: 48)
            Text(item.name).font(.callout.weight(.medium)).lineLimit(1)
            Text(subtitle).font(.caption).foregroundStyle(missing ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.secondary)).lineLimit(1).truncationMode(.head)
        }
        .opacity(missing ? 0.6 : 1)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover ? 0.08 : 0.04)))
        .contentShape(Rectangle())
        .onTapGesture { item.open() }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(PageBlocks.space))
            .onChanged { if let dragId { drag?.changed(dragId, $0) } }
            .onEnded { _ in if let dragId { drag?.ended(dragId) } })
        .help(item.target)
        .overlay(alignment: .topTrailing) {
            if hover && !locked {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Quitar el enlace (no borra nada del Mac)")
                .padding(4)
            }
        }
        .onHover { hover = $0 }
        .onAppear {
            missing = !item.isWeb && !FileManager.default.fileExists(atPath: item.target)
            store.ensureIcon(for: link)
        }
        .contextMenu {
            Button("Abrir") { item.open() }
            if !item.isWeb {
                Button("Mostrar en el Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.target)]) }
            }
            Button("Copiar la ruta") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.target, forType: .string)
            }
            if !locked {
                Divider()
                ForEach(Array(menu.enumerated()), id: \.offset) { _, entry in Button(entry.0) { entry.1() } }
                Button("Quitar el enlace") { onRemove() }
            }
        }
    }
}

// MARK: - «Editado hace poco»: lo pendiente, lo que viene y lo último tocado dentro de una página
//
// Sale solo de lo que la página tiene dentro (sus subpáginas y sus bases de datos). Un apartado sin contenido no aparece.

struct ProjectHome: View {
    let projectId: String
    @EnvironmentObject var model: AppModel

    private struct Line: Identifiable {
        let id: String
        let page: PageMeta
        let detail: String
    }

    private static let dayIn: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static let dayOut: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "d MMM"; return f
    }()

    /// Todo lo que cuelga del proyecto, a cualquier profundidad, sin lo archivado.
    private func inside() -> [PageMeta] {
        var byParent: [String: [PageMeta]] = [:]
        for p in model.pages where !p.archived { if let parent = p.parent { byParent[parent, default: []].append(p) } }
        var out: [PageMeta] = []
        var queue = [projectId]
        while let next = queue.popLast() {
            for child in byParent[next] ?? [] { out.append(child); queue.append(child.id) }
        }
        return out
    }

    private func prettyDay(_ raw: String) -> String {
        Self.dayIn.date(from: String(raw.prefix(10))).map { Self.dayOut.string(from: $0) } ?? raw
    }

    private struct Block: Identifiable {
        let id: String
        let symbol: String
        let lines: [Line]
    }

    private func summary() -> (blocks: [Block], pending: Int) {
        let all = inside()
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let today = Self.dayIn.string(from: Date())
        var pending: [Line] = []
        var dated: [(String, Line)] = []
        for row in all {
            guard let parent = row.parent, let db = byId[parent], db.isDatabase, let schema = db.schema else { continue }
            let firstDate = schema.first { $0.type == .date }.flatMap { row.props?[$0.id]?.display }.flatMap { $0.isEmpty ? nil : String($0.prefix(10)) }
            // Pendiente: filas de una base de datos con «Estado» que no están en su última opción (la de «Hecho»).
            let state = schema.first { $0.type == .select && $0.id == "estado" } ?? schema.first { $0.type == .select && $0.name.lowercased() == "estado" }
            if let state, let done = state.options?.last?.name {
                let value = row.props?[state.id]?.display ?? ""
                if value != done {
                    let parts = [value, firstDate.map(prettyDay) ?? ""].filter { !$0.isEmpty }
                    pending.append(Line(id: "t" + row.id, page: row, detail: parts.joined(separator: " · ")))
                }
            }
            if let firstDate, firstDate >= today {
                dated.append((firstDate, Line(id: "f" + row.id, page: row, detail: prettyDay(firstDate) + " · " + db.displayTitle)))
            }
        }
        let upcoming = dated.sorted { $0.0 < $1.0 }.prefix(5).map(\.1)
        let recent = all.sorted { $0.updated > $1.updated }.prefix(5).map { Line(id: "r" + $0.id, page: $0, detail: relativeDate($0.updated)) }
        let blocks = [Block(id: "Pendiente", symbol: "checklist", lines: Array(pending.prefix(6))),
                      Block(id: "Próximas fechas", symbol: "calendar", lines: Array(upcoming)),
                      Block(id: "Editado hace poco", symbol: "clock", lines: Array(recent))].filter { !$0.lines.isEmpty }
        return (blocks, pending.count)
    }

    var body: some View {
        let found = summary()
        if found.blocks.isEmpty {
            ProjectBlock(key: "resumen-" + projectId, title: "Editado hace poco") {
                EmptyView()
            } content: {
                Text("Todavía no hay nada dentro de esta página.").font(.callout).foregroundStyle(.tertiary)
            }
        } else {
            // Igual que «Editado hace poco» de Inicio: una fila por página, con su ruta y cuándo se tocó.
            ProjectBlock(key: "resumen-" + projectId, title: found.blocks.count == 1 ? found.blocks[0].id : "Resumen",
                         note: found.pending > 0 ? "\(found.pending) pendientes" : "") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(found.blocks) { block in
                        if found.blocks.count > 1 {
                            Label(block.id, systemImage: block.symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.top, block.id == found.blocks.first?.id ? 0 : 10)
                        }
                        ForEach(Array(block.lines.enumerated()), id: \.element.id) { index, line in
                            if index > 0 { Divider() }
                            Button { model.route = .page(line.page.id) } label: {
                                HStack(spacing: 12) {
                                    PageIcon(meta: line.page, size: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(line.page.displayTitle)
                                        let path = model.path(of: line.page.id).map(\.displayTitle).joined(separator: " › ")
                                        if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                                    }
                                    Spacer()
                                    Text(line.detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                                }
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
