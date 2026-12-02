import SwiftUI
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
    @State private var showIcons = false
    @FocusState private var titleFocused: Bool

    /// La página se carga al crear la vista: al cambiar de página no hay pantallazo vacío.
    init(id: String, store: Store?) {
        self.id = id
        _doc = StateObject(wrappedValue: PageDoc.preloaded(store, id))
    }

    var body: some View {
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
        .onChange(of: model.revision) { doc.reloadFromDisk() }
        .sheet(isPresented: $showHistory) {
            HistorySheet(pageId: id) { if let s = model.store { doc.load(s, id) }; model.refresh() }
                .environmentObject(model)
        }
    }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        let isDb = page.meta.isDatabase
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.isHidden(id) { archivedBanner(page) }

                iconButton(page)
                    .padding(.top, 36)

                TextField(isDb ? "Base de datos sin título" : "Sin título", text: Binding(
                    get: { doc.title },
                    set: { doc.setTitle($0.replacingOccurrences(of: "\n", with: " ")) }
                ), axis: .vertical)
                .font(.system(size: 34, weight: .bold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .padding(.bottom, 6)

                if let db = doc.parentDb {
                    RowProperties(doc: doc, db: db)
                        .padding(.top, 10)
                }

                if isDb {
                    DatabaseView(doc: doc)
                        .padding(.top, 14)
                } else {
                    PageBlocks(doc: doc)
                        .padding(.top, 14)
                }
            }
            .frame(maxWidth: isDb ? 1100 : 740, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(page.meta.displayTitle)
        .navigationSubtitle(model.path(of: id).map(\.displayTitle).joined(separator: " › "))
        .toolbar {
            ToolbarItem { Text(doc.status).font(.caption).foregroundStyle(.secondary) }
            ToolbarItem {
                Button { showHistory = true } label: { Label("Historial", systemImage: "clock.arrow.circlepath") }
                    .help("Versiones anteriores de esta página")
            }
            ToolbarItem {
                Menu {
                    if !isDb {
                        Button("Nueva subpágina") { doc.flush(); model.createPage(parent: id) }
                        Button("Nueva base de datos dentro") { doc.flush(); model.createPage(parent: id, database: true) }
                        Button("Nueva contabilidad dentro") { doc.flush(); model.createPage(parent: id, budget: true) }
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
                    } else {
                        Button("Eliminar (va al Archivo)") { doc.flush(); model.setArchived(id, true) }
                    }
                } label: { Label("Más", systemImage: "ellipsis.circle") }
            }
        }
        .onAppear { if doc.title.isEmpty && doc.content.isEmpty && !isDb { titleFocused = true } }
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

    private func iconButton(_ page: Page) -> some View {
        Button {
            showIcons = true
        } label: {
            if let icon = page.meta.icon, !icon.isEmpty {
                Text(icon).font(.system(size: 48))
            } else {
                Label("Añadir icono", systemImage: "face.smiling").font(.callout).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showIcons, arrowEdge: .bottom) {
            EmojiPicker { e in
                doc.setIcon(e)
                model.refresh()
                showIcons = false
            }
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

struct EmojiPicker: View {
    let onPick: (String?) -> Void
    @State private var custom = ""
    private let emojis = "📄 📝 📁 🗂️ 📚 📖 📌 📎 ✅ ☑️ 💡 ⭐ 🔥 🎯 🧠 🗓️ ⏰ 🏠 💼 💰 🛒 🍽️ 🍳 🥗 🏋️ ⚽ 🎮 🎲 🎨 🎬 🎵 📷 ✈️ 🗾 🚗 🐶 🌱 ❤️ 👨‍👩‍👧 🧾 🔒 🛠️ 💻 📱 🧪 📈 🏆 ⚔️ 🛡️ 🐉 🧙 🗺️ 🏰 🎁 ☕ 🌙 ☀️ 🌊 🍷 📦 🧩".split(separator: " ").map(String.init)
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
                ForEach(emojis, id: \.self) { e in
                    Button { onPick(e) } label: { Text(e).font(.system(size: 20)).frame(width: 30, height: 30) }
                        .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Otro emoji", text: $custom).onSubmit { if !custom.isEmpty { onPick(custom) } }
                Button("Todos…") { NSApp.orderFrontCharacterPalette(nil) }
                Button("Quitar") { onPick(nil) }
            }
        }
        .padding(12)
        .frame(width: 290)
    }
}
