import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Una página abierta: carga, guarda con retardo y recarga si cambia desde fuera.
@MainActor
final class PageDoc: ObservableObject {
    @Published var page: Page?
    @Published var title = ""
    @Published var content = ""
    @Published var rows: [PageMeta] = []
    @Published var children: [PageMeta] = []
    @Published var parentDb: Page?
    @Published var reloadToken = 0
    @Published var status = ""
    @Published var missing = false

    private(set) var store: Store?
    private(set) var id = ""
    private var known = ""
    private var titleWork: DispatchWorkItem?
    private var contentWork: DispatchWorkItem?
    private var pending: Bool { titleWork != nil || contentWork != nil }

    static func preloaded(_ store: Store?, _ id: String) -> PageDoc {
        let d = PageDoc()
        if let store { d.load(store, id) }
        return d
    }

    func load(_ store: Store, _ id: String, force: Bool = true) {
        self.store = store
        self.id = id
        guard let p = try? store.get(id) else { missing = true; return }
        missing = false
        if force || (p.meta.updated != known && !pending) {
            page = p
            title = p.meta.title
            if content != p.content { content = p.content; reloadToken += 1 }
            known = p.meta.updated
        } else {
            page?.meta.props = p.meta.props
        }
        let kids = store.children(of: id)
        if p.meta.isDatabase { rows = kids; children = [] } else { children = kids; rows = [] }
        parentDb = p.meta.parent.flatMap { try? store.get($0) }.flatMap { $0.meta.isDatabase ? $0 : nil }
    }

    func reloadFromDisk() {
        guard let store else { return }
        load(store, id, force: false)
    }

    private func save(_ change: @escaping (inout Page) -> Void) {
        guard let store else { return }
        do {
            let saved = try store.update(id, change)
            known = saved.meta.updated
            page = saved
            status = "Guardado"
        } catch {
            status = "No se pudo guardar: \(error.localizedDescription)"
        }
    }

    func setTitle(_ t: String) {
        title = t
        titleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.titleWork = nil
                self.save { $0.meta.title = t }
            }
        }
        titleWork = work
        status = "Guardando…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func setContent(_ c: String) {
        content = c
        contentWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.contentWork = nil
                self.save { $0.content = c }
            }
        }
        contentWork = work
        status = "Guardando…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func flush() {
        if let w = titleWork { w.cancel(); titleWork = nil; let t = title; save { $0.meta.title = t } }
        if let w = contentWork { w.cancel(); contentWork = nil; let c = content; save { $0.content = c } }
    }

    func setIcon(_ icon: String?) { save { $0.meta.icon = icon } }

    func update(_ change: @escaping (inout Page) -> Void) { save(change) }

    // MARK: Bases de datos

    func updateSchema(_ schema: [PropDef]) { save { $0.meta.schema = schema } }

    func setView(_ view: DbView) { save { $0.meta.view = view } }

    func addRow(props: [String: PropValue]? = nil) -> String? {
        guard let store else { return nil }
        let row = try? store.create(parent: id, props: props)
        reloadRows()
        return row?.meta.id
    }

    func reloadRows() {
        guard let store else { return }
        rows = store.children(of: id)
    }

    /// Guarda un valor en una fila (de esta base de datos) y crea opciones nuevas si hace falta.
    func setValue(row rowId: String, def: PropDef, value: PropValue?, schemaOwner: PageDoc? = nil) {
        guard let store else { return }
        let dbId = schemaOwner?.id ?? id
        do {
            if def.type == .title {
                try store.update(rowId) { $0.meta.title = value?.display ?? "" }
            } else {
                if let value, def.type == .select || def.type == .multiSelect, var db = try? store.get(dbId) {
                    var schema = db.meta.schema ?? []
                    if ensureOptions(&schema, [def.id: value]) {
                        db = try store.update(dbId) { $0.meta.schema = schema }
                        if dbId == id { page = db } else { parentDb = db }
                    }
                }
                try store.update(rowId) { p in
                    var props = p.meta.props ?? [:]
                    props[def.id] = value
                    p.meta.props = props
                }
            }
            if rowId == id, let p = try? store.get(id) { page = p; known = p.meta.updated }
            reloadRows()
        } catch {
            status = error.localizedDescription
        }
    }

    func archiveRow(_ rowId: String) {
        guard let store else { return }
        _ = try? store.update(rowId) { $0.meta.archived = true }
        reloadRows()
    }
}

struct PageScreen: View {
    let id: String
    @EnvironmentObject var model: AppModel
    @StateObject private var doc: PageDoc
    @State private var showHistory = false
    @State private var fullWidth: CGFloat = 900
    @State private var showIcons = false
    @FocusState private var titleFocused: Bool

    /// La página se carga al crear la vista: al cambiar de página no hay pantallazo vacío.
    init(id: String, store: Store?) {
        self.id = id
        _doc = StateObject(wrappedValue: PageDoc.preloaded(store, id))
    }

    var body: some View {
        let _ = Perf.hit("Pagina")
        Group {
            if doc.missing {
                ContentUnavailableView("Esta página ya no existe", systemImage: "doc.questionmark")
            } else if let page = doc.page {
                content(page)
            } else {
                Color.clear
            }
        }
        .onAppear { if doc.page == nil, let s = model.store { doc.load(s, id) } }
        .onDisappear { doc.flush() }
        .onReceive(model.diskChanged) { doc.reloadFromDisk() }
        .sheet(isPresented: $showHistory) {
            HistorySheet(pageId: id) { if let s = model.store { doc.load(s, id) }; model.refresh() }
                .environmentObject(model)
        }
    }

    /// Ancho del contenido: todas las páginas ocupan la ventana entera.
    private var columnWidth: CGFloat { max(320, fullWidth - 96) }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        let isDb = page.meta.isDatabase
        let locked = page.meta.isLocked
        let column = columnWidth
        ScrollView {
            // Portada, a todo lo ancho.
            if let file = page.meta.coverFile, let image = PageIcon.image(named: file) {
                Color.clear.frame(height: 190)
                    .overlay(Image(nsImage: image).resizable().scaledToFill())
                    .clipped()
            }
            VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if model.isHidden(id) { archivedBanner(page) }
                if locked {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill").foregroundStyle(Theme.yellow)
                        Text("Página bloqueada: no se puede cambiar.").font(.callout)
                        Spacer()
                        Button("Desbloquear") { setLocked(false) }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.yellow.opacity(0.12)))
                    .padding(.top, 16)
                }

                iconButton(page)
                    .padding(.top, locked ? 16 : 36)
                    .disabled(locked)

                TextField(isDb ? "Base de datos sin título" : "Sin título", text: Binding(
                    get: { doc.title },
                    set: { doc.setTitle($0.replacingOccurrences(of: "\n", with: " ")) }
                ), axis: .vertical)
                .font(.system(size: 34, weight: .bold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .disabled(locked)
                .padding(.bottom, 6)

                if let db = doc.parentDb {
                    RowProperties(doc: doc, db: db)
                        .padding(.top, 10)
                        .disabled(locked)
                }

                if isDb {
                    DatabaseView(doc: doc)
                        .padding(.top, 14)
                        .disabled(locked)
                }
            }
            .padding(.leading, MarkdownTextView.gutter)
            .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
            // El contenido va fuera de la columna estrecha: empieza un margen antes (el «+» y la flecha de cada línea)
            // y las tablas anchas pueden llegar hasta el borde derecho de la ventana.
            if page.meta.isWhiteboard {
                // Alineada con el título y con el mismo aire a los dos lados.
                WhiteboardView(doc: doc, locked: locked)
                    .padding(.top, 14)
                    .padding(.leading, MarkdownTextView.gutter)
                    .padding(.trailing, MarkdownTextView.gutter - 14)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
            } else if !isDb {
                PageBlocks(doc: doc, locked: locked)
                    .padding(.top, 14)
                    .environment(\.pageColumn, column)
            }
            }
            .padding(.leading, max(2, (fullWidth - column) / 2 - MarkdownTextView.gutter))
            .padding(.trailing, 16)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width, initial: true) { _, w in fullWidth = w }
            })
        }
        .navigationTitle(page.meta.displayTitle)
        .navigationSubtitle(model.path(of: id).map(\.displayTitle).joined(separator: " › "))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Text(doc.status).font(.caption).foregroundStyle(.secondary) }
            ToolbarItem(placement: .primaryAction) {
                Button { showHistory = true } label: { Label("Historial", systemImage: "clock.arrow.circlepath") }
                    .help("Versiones anteriores de esta página")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle(isOn: Binding(get: { locked }, set: { setLocked($0) })) {
                        Label("Bloquear página", systemImage: "lock")
                    }
                    Divider()
                    if !isDb && !locked {
                        Button("Nueva subpágina") { doc.flush(); model.createPage(parent: id) }
                        Button("Nueva base de datos dentro") { doc.flush(); model.createPage(parent: id, database: true) }
                        Button("Nuevas cuentas dentro") { doc.flush(); model.createPage(parent: id, budget: true) }
                        Button("Nuevas tareas dentro") { doc.flush(); model.createPage(parent: id, tasks: true) }
                        Button("Nueva pizarra dentro") { doc.flush(); model.createPage(parent: id, whiteboard: true) }
                        if doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && doc.children.isEmpty && doc.parentDb == nil {
                            Button("Convertir en base de datos") {
                                doc.update { $0.meta.type = "database"; $0.meta.schema = defaultSchema(); $0.meta.view = DbView(kind: "table") }
                                model.refresh()
                            }
                        }
                        Divider()
                    }
                    Button("Mostrar en el Finder") {
                        if let url = model.store?.pagesDir.appendingPathComponent(id + ".md") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Divider()
                    if page.meta.archived {
                        Button("Restaurar del Archivo") { model.setArchived(id, false); doc.reloadFromDisk() }
                    } else if !locked {
                        Button("Eliminar (va al Archivo)") { doc.flush(); model.setArchived(id, true) }
                    }
                } label: { Label("Más", systemImage: "ellipsis.circle") }
            }
        }
        .onAppear { if doc.title.isEmpty && doc.content.isEmpty && !isDb { titleFocused = true } }
    }

    /// Bloquea o desbloquea la página (se guarda en la propia página).
    private func setLocked(_ value: Bool) {
        doc.flush()
        doc.update { $0.meta.locked = value ? true : nil }
        model.refresh()
    }

    private func archivedBanner(_ page: Page) -> some View {
        HStack {
            Image(systemName: "archivebox").foregroundStyle(Theme.green)
            Text("Esta página está en el Archivo. No se ha borrado nada.")
            Spacer()
            Button("Restaurar") {
                let target = page.meta.archived ? id : (model.path(of: id).last { $0.archived }?.id ?? id)
                model.setArchived(target, false)
                doc.reloadFromDisk()
            }
        }
        .padding(12)
        .background(Theme.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 16)
    }

    /// Usa una imagen del Mac como icono de la página (se copia a la carpeta de datos).
    private func uploadIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar como icono"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
              let saved = try? model.store?.saveAttachment(data: data, name: url.lastPathComponent) else { return }
        doc.setIcon("adjunto:" + (saved as NSString).lastPathComponent)
        model.refresh()
    }

    private func iconButton(_ page: Page) -> some View {
        Button {
            // Como en Notion: «Añadir icono» pone uno al azar; pulsando sobre el icono se elige otro.
            if page.meta.icon == nil, let lucky = EmojiGroup.all.dropLast().flatMap(\.items).randomElement() {
                doc.setIcon(lucky.emoji)
                model.refresh()
            } else {
                showIcons = true
            }
        } label: {
            if page.meta.iconFile != nil {
                PageIcon(meta: page.meta, size: 56)
            } else if let icon = page.meta.emoji {
                Text(icon).font(.system(size: 48))
            } else {
                Label("Añadir icono", systemImage: "face.smiling").font(.callout).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showIcons, arrowEdge: .bottom) {
            EmojiPicker(onPick: { e in
                doc.setIcon(e)
                model.refresh()
                showIcons = false
            }, onUpload: {
                showIcons = false
                uploadIcon()
            })
        }
    }
}

struct SubpagesSection: View {
    @ObservedObject var doc: PageDoc
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 12)
            HStack {
                Text("Subpáginas").font(.headline).foregroundStyle(.secondary)
                Spacer()
                Button { doc.flush(); model.createPage(parent: doc.id) } label: { Label("Subpágina", systemImage: "doc.badge.plus") }
                Button { doc.flush(); model.createPage(parent: doc.id, database: true) } label: { Label("Base de datos", systemImage: "tablecells.badge.ellipsis") }
            }
            .buttonStyle(.borderless)
            ForEach(doc.children) { c in
                Button { doc.flush(); model.route = .page(c.id) } label: {
                    HStack(spacing: 10) {
                        PageIcon(meta: c)
                        Text(c.displayTitle)
                        Spacer()
                        Text(relativeDate(c.updated)).font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
            }
        }
        .padding(.top, 40)
    }
}

struct RowProperties: View {
    @ObservedObject var doc: PageDoc
    let db: Page
    @EnvironmentObject var model: AppModel
    var body: some View {
        let props = (db.meta.schema ?? []).filter { $0.type != .title }
        VStack(alignment: .leading, spacing: 2) {
            ForEach(props) { def in
                HStack(alignment: .center, spacing: 12) {
                    Label(def.name, systemImage: def.type.symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: 150, alignment: .leading)
                        .lineLimit(1)
                    PropertyEditor(def: def, value: doc.page?.meta.props?[def.id], activeToggle: db.meta.view?.budget?.active == def.id) { v in
                        doc.setValue(row: doc.id, def: def, value: v, schemaOwner: nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 30)
            }
            Button("Ver toda la base de datos") { model.route = .page(db.meta.id) }
                .buttonStyle(.link)
                .font(.caption)
                .padding(.top, 4)
            Divider().padding(.top, 10)
        }
    }
}

/// Un grupo de emojis («Animales y naturaleza») con las palabras por las que se encuentra cada uno.
struct EmojiGroup: Identifiable {
    struct Item: Identifiable {
        let emoji: String
        let words: String
        var id: String { emoji }
    }
    let name: String
    var items: [Item]
    var id: String { name }

    static func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

    /// Todos los emojis, leídos una sola vez.
    static let all: [EmojiGroup] = {
        var groups: [EmojiGroup] = []
        for line in EmojiData.raw.split(separator: "\n") {
            if line.hasPrefix("#") {
                groups.append(EmojiGroup(name: String(line.dropFirst()), items: []))
            } else if let bar = line.firstIndex(of: "|"), !groups.isEmpty {
                groups[groups.count - 1].items.append(Item(emoji: String(line[..<bar]), words: fold(String(line[line.index(after: bar)...]))))
            }
        }
        return groups
    }()
}

/// Elegir el icono de una página, como en Notion: buscador, recientes, todos los emojis por grupos,
/// uno al azar, subir una imagen propia y quitar el icono.
struct EmojiPicker: View {
    let onPick: (String?) -> Void
    /// Si se da, aparece «Subir imagen» para usar una imagen propia como icono.
    var onUpload: (() -> Void)? = nil
    @State private var query = ""
    @AppStorage("emojisRecientes") private var recentRaw = ""
    @FocusState private var searching: Bool

    private static let columns = Array(repeating: GridItem(.fixed(32), spacing: 2), count: 11)
    private var recents: [String] { recentRaw.split(separator: " ").map(String.init) }

    private func choose(_ emoji: String) {
        var list = recents.filter { $0 != emoji }
        list.insert(emoji, at: 0)
        recentRaw = list.prefix(22).joined(separator: " ")
        onPick(emoji)
    }

    private var results: [EmojiGroup.Item] {
        let words = EmojiGroup.fold(query).split(separator: " ")
        guard !words.isEmpty else { return [] }
        var out: [EmojiGroup.Item] = []
        for group in EmojiGroup.all {
            for item in group.items where words.allSatisfy({ item.words.contains($0) }) { out.append(item) }
        }
        return out
    }

    private func grid(_ emojis: [String]) -> some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 2) {
            ForEach(emojis, id: \.self) { e in EmojiCell(emoji: e) { choose(e) } }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 8).padding(.bottom, 2)
    }

    var body: some View {
        let found = results
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("Emoji").font(.callout.weight(.semibold))
                if let onUpload { Button("Subir imagen", action: onUpload) }
                Spacer()
                Button("Quitar") { onPick(nil) }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            Divider()
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filtrar…", text: $query)
                        .textFieldStyle(.plain)
                        .focused($searching)
                        .onSubmit { if let first = found.first { choose(first.emoji) } }
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                Button {
                    let pool = EmojiGroup.all.dropLast().flatMap(\.items)
                    if let lucky = pool.randomElement() { choose(lucky.emoji) }
                } label: {
                    Image(systemName: "shuffle").frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Uno al azar")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        if found.isEmpty {
                            Text("Ningún emoji con ese nombre.").font(.callout).foregroundStyle(.secondary).padding(.top, 12)
                        } else {
                            title("Resultados")
                            grid(found.map(\.emoji))
                        }
                    } else {
                        if !recents.isEmpty {
                            title("Recientes")
                            grid(recents)
                        }
                        ForEach(EmojiGroup.all) { group in
                            title(group.name)
                            grid(group.items.map(\.emoji))
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .frame(width: 404, height: 400)
        .onAppear { searching = true }
    }
}

private struct EmojiCell: View {
    let emoji: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Text(emoji)
            .font(.system(size: 22))
            .frame(width: 32, height: 32)
            .background(Color.primary.opacity(hover ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { hover = $0 }
    }
}
