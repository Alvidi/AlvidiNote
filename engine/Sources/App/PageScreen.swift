import SwiftUI
import UniformTypeIdentifiers
import AppKit
import Combine

/// Una página abierta: carga, guarda con retardo y recarga si cambia desde fuera.
@MainActor
final class PageDoc: ObservableObject {
    @Published var page: Page?
    @Published var title = ""
    /// El texto de la página. No avisa solo: al escribir cambia en cada tecla y eso no debe repintar la página entera.
    /// Quien lo cambia de verdad (recargar, deshacer, mover un bloque) avisa con `replaceContent` o `setContent`.
    var content: String {
        // Lo escrito y aún sin pasar al texto de la página se pasa ahora, la primera vez que alguien lo pide.
        if let pending = unsynced { unsynced = nil; storedContent = pending() }
        return storedContent
    }
    private var storedContent = ""
    /// Cómo sacar el texto entero de la página con lo último que se ha escrito (se calcula solo cuando hace falta).
    private var unsynced: (() -> String)?
    @Published var rows: [PageMeta] = []
    @Published var children: [PageMeta] = []
    @Published var parentDb: Page?
    @Published var reloadToken = 0
    /// Pide poner el cursor al final del título (al borrar en la línea vacía de antes del primer bloque). No repinta nada.
    let titleRequest = PassthroughSubject<Void, Never>()
    /// «Guardando…» / «Guardado». Va aparte: al cambiar solo se repinta ese letrero, no la página.
    let saving = SaveStatus()
    var status: String {
        get { saving.text }
        set { if saving.text != newValue { saving.text = newValue } }
    }
    @Published var missing = false
    /// Las versiones anteriores, abiertas desde el botón de la barra de arriba.
    @Published var showHistory = false

    private(set) var store: Store?
    private(set) var id = ""
    private var known = ""
    private var titleWork: DispatchWorkItem?
    private var contentWork: DispatchWorkItem?
    private var pending: Bool { titleWork != nil || contentWork != nil }

    /// Las páginas abiertas ahora mismo (también las bases de datos insertadas): al cerrar la app se guarda lo pendiente de todas.
    private static let live = NSHashTable<PageDoc>.weakObjects()
    init() { PageDoc.live.add(self) }

    /// Al cerrar la app (⌘Q, o al instalar una versión nueva): lo que estaba a punto de guardarse se guarda ya.
    static func flushAll() { for doc in live.allObjects { doc.flush() } }

    static func preloaded(_ store: Store?, _ id: String) -> PageDoc {
        let d = PageDoc()
        let before = CACurrentMediaTime()
        if let store { d.load(store, id) }
        PageTiming.reading = CACurrentMediaTime() - before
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
            if content != p.content { replaceContent(p.content); reloadToken += 1 }
            known = p.meta.updated
        } else {
            page?.meta.props = p.meta.props
        }
        let kids = store.children(of: id)
        if p.meta.isDatabase { rows = kids; children = [] } else { children = kids; rows = [] }
        parentDb = p.meta.parent.flatMap { try? store.get($0) }.flatMap { $0.meta.isDatabase ? $0 : nil }
        if p.meta.isDatabase, let fixed = adoptLooseOptions(store, db: p, rows: kids) { page = fixed; known = fixed.meta.updated }
        if let db = parentDb, let fixed = adoptLooseOptions(store, db: db, rows: store.children(of: db.meta.id)) { parentDb = fixed }
    }

    func reloadFromDisk() {
        guard let store else { return }
        // Lo normal (tras un guardado propio, o un cambio en otra página): lo de esta página no ha cambiado. Se comprueba
        // con la lista, que ya está leída, y no se vuelve a leer el archivo, sus filas ni su base de datos.
        let all = store.list()
        if let current = page, let mine = all.first(where: { $0.id == id }), mine == current.meta {
            let kids = all.filter { $0.parent == id && !$0.archived }
            let shown = current.meta.isDatabase ? rows : children
            let parentSame = parentDb.map { db in all.first(where: { $0.id == db.meta.id }) == db.meta } ?? true
            if kids == shown && parentSame { return }
        }
        load(store, id, force: false)
    }

    private func save(_ change: @escaping (inout Page) -> Void) {
        guard let store else { return }
        do {
            let saved = try store.update(id, keepingChangesSince: known, change)
            known = saved.meta.updated
            page = saved
            if status != "Guardado" { status = "Guardado" }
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
        // Solo se avisa si cambia: cada aviso hace repintar la página entera, y esto pasa a cada tecla.
        if status != "Guardando…" { status = "Guardando…" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: Deshacer y rehacer (toda la página: texto, tablas, bloques movidos o quitados…)

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var undoStack: [String] = []
    private var redoStack: [String] = []
    private var lastStep = Date.distantPast
    /// Cuándo fue el último cambio de texto que se puede deshacer.
    var lastChange: Date { lastStep }

    private static func lineCount(_ s: String) -> Int {
        // Sobre una copia seguida en memoria: contar letra a letra un texto que viene del editor era lento en páginas largas.
        var s = s
        s.makeContiguousUTF8()
        return s.utf8.withContiguousStorageIfAvailable { bytes in bytes.reduce(1) { $1 == 10 ? $0 + 1 : $0 } } ?? s.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }

    /// Guarda cómo estaba la página antes de un cambio. Lo que se teclea seguido cuenta como un solo paso.
    private func remember(before new: String) {
        guard new != content else { return }
        let pause = Date().timeIntervalSince(lastStep) > 1.2
        if pause || Self.lineCount(new) != Self.lineCount(content) {
            undoStack.append(content)
            if undoStack.count > 120 { undoStack.removeFirst(undoStack.count - 120) }
        }
        lastStep = Date()
        redoStack = []
        if !canUndo { canUndo = !undoStack.isEmpty }
        if canRedo { canRedo = false }
    }

    /// Pone otro texto en la página (recargado, restaurado, cambiado por un bloque) y avisa para repintarla.
    private func replaceContent(_ text: String) {
        objectWillChange.send()
        unsynced = nil
        storedContent = text
    }

    private func restore(_ text: String) {
        contentWork?.cancel()
        contentWork = nil
        replaceContent(text)
        reloadToken += 1
        save { $0.content = text }
        lastStep = .distantPast
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(content)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(content)
        restore(next)
    }

    func setContent(_ c: String) {
        remember(before: c)
        replaceContent(c)
        saveContentSoon()
    }

    /// Se ha escrito dentro de un texto de la página. Su editor ya enseña lo nuevo, así que la página no se repinta ni se
    /// rehace su texto entero en cada tecla: se apunta cómo sacarlo (`current`) y se saca al guardar o cuando alguien lo pide.
    /// Hay que llamarlo ANTES de cambiar la lista de bloques: así `content` todavía es lo de antes de la tecla (para deshacer).
    func typing(lineBreak: Bool, current: @escaping () -> String) {
        // Lo que se teclea seguido cuenta como un solo paso de deshacer, igual que en `remember`.
        if Date().timeIntervalSince(lastStep) > 1.2 || lineBreak {
            undoStack.append(content)
            if undoStack.count > 120 { undoStack.removeFirst(undoStack.count - 120) }
        }
        lastStep = Date()
        if !redoStack.isEmpty { redoStack = [] }
        if !canUndo { canUndo = !undoStack.isEmpty }
        if canRedo { canRedo = false }
        unsynced = current
        saveContentSoon()
    }

    /// Pasa ya al texto de la página lo último escrito (antes de un cambio de bloques, para que deshacer guarde lo de antes).
    func settle() { _ = content }

    /// Guarda el texto 0,6 s después del último cambio, con lo que haya entonces.
    private func saveContentSoon() {
        contentWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.contentWork = nil
                let c = self.content
                self.save { $0.content = c }
            }
        }
        contentWork = work
        if status != "Guardando…" { status = "Guardando…" }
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

    /// Cambia las opciones (etiquetas) de una propiedad: colores, nombres o quitar una. Vale desde la base de datos y desde
    /// la ficha de una de sus filas. Las filas que llevaban la opción renombrada o quitada se ponen al día.
    func editOptions(def: PropDef, options: [SelectOption], rename: (String, String)? = nil, removed: String? = nil) {
        guard let store else { return }
        let dbId = page?.meta.isDatabase == true ? id : (parentDb?.meta.id ?? id)
        do {
            let db = try store.update(dbId) { p in
                p.meta.schema = (p.meta.schema ?? []).map { $0.id == def.id ? PropDef(id: $0.id, name: $0.name, type: $0.type, options: options) : $0 }
            }
            for row in store.children(of: dbId, includeArchived: true) {
                guard let value = row.props?[def.id] else { continue }
                var names = value.strings
                if let rename { names = names.map { $0 == rename.0 ? rename.1 : $0 } }
                if let removed { names.removeAll { $0 == removed } }
                guard names != value.strings else { continue }
                let fresh: PropValue? = names.isEmpty ? nil : (def.type == .select ? .text(names[0]) : .list(names))
                try store.update(row.id) { p in
                    var props = p.meta.props ?? [:]
                    props[def.id] = fresh
                    p.meta.props = props
                }
            }
            if dbId == id { page = db; known = db.meta.updated } else {
                parentDb = db
                if let p = try? store.get(id) { page = p; known = p.meta.updated }
            }
            reloadRows()
        } catch {}
    }

    /// Etiquetas que alguna fila lleva puestas pero no están en la lista de opciones (se crearon cuando la ficha
    /// de una fila no las apuntaba): se añaden, para que salgan en el desplegable y tengan su color.
    private func adoptLooseOptions(_ store: Store, db: Page, rows: [PageMeta]) -> Page? {
        var schema = db.meta.schema ?? []
        var changed = false
        for row in rows { if let props = row.props, ensureOptions(&schema, props) { changed = true } }
        guard changed else { return nil }
        return try? store.update(db.meta.id) { $0.meta.schema = schema }
    }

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
        // En la ficha de una fila, las opciones viven en su base de datos, no en la fila.
        let dbId = schemaOwner?.id ?? (page?.meta.isDatabase == true ? id : (parentDb?.meta.id ?? id))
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
    /// Los botones de la barra de arriba (viven fuera de la página, ver `PageHost`).
    var bar: PageBar?
    @State private var fullWidth: CGFloat
    /// El ancho que tenía la última página abierta. La siguiente nace ya con él: así sus textos no se colocan dos veces
    /// (una con un ancho supuesto y otra con el de verdad) cada vez que se cambia de página.
    private static var lastWidth: CGFloat?
    @State private var showIcons = false
    @FocusState private var titleFocused: Bool

    /// La página se carga al crear la vista: al cambiar de página no hay pantallazo vacío.
    init(id: String, store: Store?, bar: PageBar? = nil) {
        self.id = id
        self.bar = bar
        _doc = StateObject(wrappedValue: PageDoc.preloaded(store, id))
        _fullWidth = State(initialValue: Self.lastWidth ?? LayoutMetrics.shared.detailWidth)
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
        .onAppear { bar?.show(doc, id: id, model: model); WindowTitle.set(doc.page?.meta.displayTitle) }
        .onAppear { PageTiming.shown(blocks: doc.content.components(separatedBy: "\n\n").count, rows: doc.rows.count) }
        .onDisappear { doc.flush() }
        .onReceive(model.diskChanged) { doc.reloadFromDisk() }
        .sheet(isPresented: $doc.showHistory) {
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
                    set: { new in
                        // Intro en el título baja a escribir en la primera línea de la página.
                        if new.contains("\n") {
                            doc.setTitle(new.replacingOccurrences(of: "\n", with: new.count - doc.title.count > 1 ? " " : ""))
                            titleFocused = false
                            DispatchQueue.main.async { MarkdownTextView.focusFirst() }
                        } else {
                            doc.setTitle(new)
                        }
                    }
                ), axis: .vertical)
                .font(.system(size: 34, weight: .bold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .disabled(locked)
                .padding(.bottom, 6)

                // «N páginas enlazan aquí» (solo si alguna la enlaza en su texto).
                Backlinks(id: id)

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
                // Lo que hay dentro sin enlazar en el texto no se queda escondido.
                UnplacedChildren(doc: doc)
                    .padding(.top, 24)
                    .padding(.leading, MarkdownTextView.gutter)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
            }
            }
            .padding(.leading, max(2, (fullWidth - column) / 2 - MarkdownTextView.gutter))
            .padding(.trailing, 16)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width, initial: true) { _, w in
                    Self.lastWidth = w
                    if abs(fullWidth - w) > 0.5 { fullWidth = w }
                }
            })
        }
        // ⌘Z y ⇧⌘Z hacen lo mismo que las flechas de la barra (mover un bloque, quitarlo, crear algo…).
        .focusedSceneValue(\.pageUndo, locked || page.meta.isWhiteboard ? nil : PageUndo(undo: undoStep, redo: { doc.redo() }))
        // Sin .navigationTitle: la barra no enseña el título, y cambiarlo en cada página hacía que SwiftUI rehiciera
        // la barra de la ventana entera. El nombre de la ventana (menú Ventana, Mission Control) se pone aparte, al
        // terminar de abrir (`WindowTitle`).
        .onAppear { if doc.title.isEmpty && doc.content.isEmpty && !isDb { titleFocused = true } }
        .onReceive(doc.titleRequest) {
            titleFocused = true
            Self.caretToTitleEnd(doc.title, ticks: 8, found: false)
        }
    }

    /// Al ponerse en el título, macOS lo elige entero (y la tecla siguiente lo borraría todo): el cursor se deja al final,
    /// como en Notion. El título tarda un instante en tener el cursor, así que se mira varias veces seguidas (y solo se
    /// toca si sigue elegido entero: si ya se ha movido el cursor, se deja).
    private static func caretToTitleEnd(_ title: String, ticks: Int, found: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
            var found = found
            let editor = NSApp.windows.lazy.compactMap { $0.firstResponder as? NSTextView }
                .first { !($0 is MarkdownTextView) && $0.string == title }
            if let editor {
                found = true
                let length = (editor.string as NSString).length
                if length > 0, editor.selectedRange() == NSRange(location: 0, length: length) {
                    editor.setSelectedRange(NSRange(location: length, length: 0))
                }
            }
            if ticks > 1 { caretToTitleEnd(title, ticks: ticks - 1, found: found) }
            else if !found { Journal.log("Página: el cursor no ha llegado al título") }
        }
    }

    /// Deshace lo último (ver `PageActions.undo`).
    private func undoStep() { PageActions.undo(doc, id: id, model: model) }

    private func setLocked(_ value: Bool) { PageActions.setLocked(value, doc: doc, model: model) }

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

// MARK: - La barra de arriba de las páginas

/// La página que está delante, para los botones de la barra de arriba. Esos botones viven fuera de cada página: al
/// pasar de una página a otra se quedan donde están y solo cambian de página. Antes se quitaban y se volvían a crear
/// en cada cambio, y la ventana recolocaba su barra entera: era una buena parte de lo que tardaba en abrir una página.
final class PageBar: ObservableObject {
    @Published private(set) var doc: PageDoc?
    private(set) var id = ""
    private(set) weak var model: AppModel?

    func show(_ doc: PageDoc, id: String, model: AppModel) {
        self.id = id
        self.model = model
        if self.doc !== doc { self.doc = doc }
    }
}

/// Una página con su barra de arriba. La página se crea nueva para cada una (`.id`); la barra se queda.
struct PageHost: View {
    let id: String
    let store: Store?
    /// Sin observarla: esta vista no tiene que repintarse cuando cambia de página la barra, solo sus botones.
    @State private var bar = PageBar()

    var body: some View {
        PageScreen(id: id, store: store, bar: bar).id(id)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { PageBarItem(bar: bar, kind: .status) }
                ToolbarItem(placement: .primaryAction) { PageBarItem(bar: bar, kind: .undo) }
                ToolbarItem(placement: .primaryAction) { PageBarItem(bar: bar, kind: .redo) }
                ToolbarItem(placement: .primaryAction) { PageBarItem(bar: bar, kind: .history) }
                ToolbarItem(placement: .primaryAction) { FavoriteBarItem(bar: bar) }
                ToolbarItem(placement: .primaryAction) { PageBarItem(bar: bar, kind: .more) }
            }
    }
}

private struct PageBarItem: View {
    enum Kind { case status, undo, redo, history, more }
    @ObservedObject var bar: PageBar
    let kind: Kind

    var body: some View {
        if let doc = bar.doc, let model = bar.model {
            PageBarButton(doc: doc, model: model, id: bar.id, kind: kind)
        } else {
            // Un instante, mientras la primera página aún no ha salido: los mismos botones, quietos.
            switch kind {
            case .status: Text("").font(.caption)
            case .undo: Button {} label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }.disabled(true)
            case .redo: Button {} label: { Label("Rehacer", systemImage: "arrow.uturn.forward") }.disabled(true)
            case .history: Button {} label: { Label("Historial", systemImage: "clock.arrow.circlepath") }.disabled(true)
            case .more: Menu {} label: { Label("Más", systemImage: "ellipsis.circle") }.disabled(true)
            }
        }
    }
}

/// La estrella de favoritos de la barra: sigue a la página que está delante (ver Favorites.swift).
private struct FavoriteBarItem: View {
    @ObservedObject var bar: PageBar

    var body: some View {
        FavoriteStar(id: bar.doc == nil ? "" : bar.id, title: { bar.model?.title(bar.id) ?? bar.id })
    }
}

private struct PageBarButton: View {
    @ObservedObject var doc: PageDoc
    /// Sin observar: solo «Deshacer» necesita saber lo último creado, y lo mira él (`UndoBarButton`).
    let model: AppModel
    let id: String
    let kind: PageBarItem.Kind

    var body: some View {
        let locked = doc.page?.meta.isLocked ?? false
        let isDb = doc.page?.meta.isDatabase ?? false
        switch kind {
        case .status:
            SaveStatusLabel(status: doc.saving)
        case .undo:
            UndoBarButton(doc: doc, id: id, locked: locked)
        case .redo:
            Button { doc.redo() } label: { Label("Rehacer", systemImage: "arrow.uturn.forward") }
                .help("Volver a hacer lo deshecho")
                .disabled(!doc.canRedo || locked)
        case .history:
            Button { doc.showHistory = true } label: { Label("Historial", systemImage: "clock.arrow.circlepath") }
                .help("Versiones anteriores de esta página")
        case .more:
            Menu {
                Toggle(isOn: Binding(get: { locked }, set: { PageActions.setLocked($0, doc: doc, model: model) })) {
                    Label("Bloquear página", systemImage: "lock")
                }
                Divider()
                if !isDb && !locked {
                    Button("Nueva subpágina") { doc.flush(); model.createPage(parent: id) }
                    if doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && doc.children.isEmpty && doc.parentDb == nil {
                        Button("Convertir en base de datos") {
                            // Lo escrito justo antes puede no haber repintado este menú: se mira otra vez al pulsar.
                            guard doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            doc.update { $0.meta.type = "database"; $0.meta.schema = defaultSchema(); $0.meta.view = DbView(kind: "table") }
                            model.refresh()
                        }
                    }
                    Divider()
                }
                if !locked, !(doc.page?.meta.archived ?? false) {
                    Button("Mover a…") { doc.flush(); model.moving = MoveRequest(id: id) }
                    Button("Duplicar") { doc.flush(); if let copy = model.duplicate(id) { model.route = .page(copy) } }
                }
                Button("Mostrar en el Finder") {
                    if let url = model.store?.pagesDir.appendingPathComponent(id + ".md") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Divider()
                if doc.page?.meta.archived ?? false {
                    Button("Restaurar del Archivo") { model.setArchived(id, false); doc.reloadFromDisk() }
                } else if !locked {
                    Button("Archivar") { doc.flush(); model.setArchived(id, true) }
                }
            } label: { Label("Más", systemImage: "ellipsis.circle") }
        }
    }
}

/// «Deshacer» de la barra. Lo último pudo ser crear algo dentro (un tablero, una subpágina): eso también se deshace.
private struct UndoBarButton: View {
    @ObservedObject var doc: PageDoc
    @EnvironmentObject var model: AppModel
    let id: String
    let locked: Bool

    var body: some View {
        let made = model.lastCreated.flatMap { $0.parent == id ? $0 : nil }
        Button { PageActions.undo(doc, id: id, model: model) } label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }
            .help("Deshacer el último cambio de esta página")
            .disabled((!doc.canUndo && made == nil) || locked)
    }
}

/// El nombre de la ventana con la página abierta, puesto directamente y un momento después de que se vea.
enum WindowTitle {
    static func set(_ title: String?) {
        guard let title else { return }
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.toolbar != nil })
            else { return }
            if window.title != title { window.title = title }
        }
    }
}

/// Lo que hacen a la vez la página y su barra de arriba.
@MainActor
enum PageActions {
    /// Deshace lo último: si fue crear algo dentro de la página (una subpágina, un tablero), lo retira; si no, el
    /// último cambio del texto o de los bloques.
    static func undo(_ doc: PageDoc, id: String, model: AppModel) {
        if TableGridView.beingEdited?.undoInCell(redo: false) == true { return }
        if let made = model.lastCreated, made.parent == id, made.at > doc.lastChange { model.undoLastCreation() } else { doc.undo() }
    }

    /// Bloquea o desbloquea la página (se guarda en la propia página).
    static func setLocked(_ value: Bool, doc: PageDoc, model: AppModel) {
        doc.flush()
        doc.update { $0.meta.locked = value ? true : nil }
        model.refresh()
    }
}

/// Deshacer y rehacer de la página que está delante, para los atajos de teclado.
struct PageUndo {
    let undo: () -> Void
    let redo: () -> Void
}

private struct PageUndoKey: FocusedValueKey { typealias Value = PageUndo }
extension FocusedValues {
    var pageUndo: PageUndo? {
        get { self[PageUndoKey.self] }
        set { self[PageUndoKey.self] = newValue }
    }
}

/// «Deshacer» y «Rehacer» del menú Edición. En una página deshacen sus cambios (texto y bloques); si se está
/// escribiendo en un campo (un título, una celda), deshacen lo tecleado ahí, como siempre.
struct UndoCommands: Commands {
    @FocusedValue(\.pageUndo) private var page

    private func typingInField() -> Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true
    }

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Deshacer") {
                if TableGridView.beingEdited?.undoInCell(redo: false) == true { return }
                if let page, !typingInField() { page.undo() } else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z")
            Button("Rehacer") {
                if TableGridView.beingEdited?.undoInCell(redo: true) == true { return }
                if let page, !typingInField() { page.redo() } else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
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
                    .optionsEditor { options, rename, removed in doc.editOptions(def: def, options: options, rename: rename, removed: removed) }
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

/// El letrero «Guardando…» / «Guardado» de la barra de arriba, aparte de la página para que al cambiar no la repinte.
@MainActor
final class SaveStatus: ObservableObject {
    @Published var text = ""
}

struct SaveStatusLabel: View {
    @ObservedObject var status: SaveStatus
    var body: some View { Text(status.text).font(.caption).foregroundStyle(.secondary) }
}

/// Cronómetro de cuánto tarda una página en verse desde que se pide. Apunta en el diario solo números
/// (milisegundos y tamaño), nunca lo que hay escrito, y solo cuando la espera se nota.
enum PageTiming {
    static var started: CFTimeInterval = 0 { didSet { if started > 0 { Turns.begin(started) } } }
    static var reading: CFTimeInterval = 0

    static func shown(blocks: Int, rows: Int) {
        let begun = started, read = reading
        guard begun > 0 else { return }
        started = 0
        let built = CACurrentMediaTime()
        // Dos vueltas del bucle principal: la primera coloca, la segunda ya ha pintado.
        DispatchQueue.main.async { DispatchQueue.main.async {
            let total = Int((CACurrentMediaTime() - begun) * 1000)
            let turns = Turns.end()
            // En la copia de pruebas se apunta siempre, para poder medir también lo que ya va rápido.
            guard total >= 60 || TestMode.on else { return }
            Journal.log("Página: tarda \(total) ms en verse (leer \(Int(read * 1000)) ms, montar \(Int((built - begun - read) * 1000)) ms, pintar \(Int((CACurrentMediaTime() - built) * 1000)) ms; \(blocks) párrafos, \(rows) filas)" + turns)
        } }
    }

    /// Solo en la copia de pruebas: cuánto trabaja el programa en cada vuelta del bucle principal mientras se abre una
    /// página, y cuánto espera entre vuelta y vuelta. Así se ve si el tiempo es una vuelta larga o varias pasadas.
    enum Turns {
        private static var observer: CFRunLoopObserver?
        private static var on = false
        private static var mark: CFTimeInterval = 0
        private static var parts: [String] = []

        static func begin(_ at: CFTimeInterval) {
            guard TestMode.on else { return }
            if observer == nil {
                let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
                // Lo último antes de dormir (después de colocar y pintar) y lo primero al despertar.
                let obs = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { _, activity in
                    guard on else { return }
                    let now = CACurrentMediaTime()
                    let ms = Int((now - mark) * 1000)
                    if activity == .beforeWaiting { parts.append("\(ms)") } else if ms > 0 { parts.append("(\(ms))") }
                    mark = now
                }
                CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
                observer = obs
            }
            on = true
            mark = at
            parts = []
        }

        /// « · vueltas 40 (2) 75 …»: trabajo de cada vuelta y, entre paréntesis, la espera hasta la siguiente.
        static func end() -> String {
            guard on else { return "" }
            on = false
            return parts.isEmpty ? "" : " · vueltas " + parts.joined(separator: " ")
        }
    }
}

/// Cuánto tarda en verse cada tecla, desde que se pulsa hasta que la página ya está repintada. Se apunta en el diario
/// un resumen (nunca lo escrito): cuántas teclas, la media, la peor y cuántas pasaron de 50 ms, que es cuando se nota.
@MainActor
enum TypingTiming {
    private static var count = 0
    private static var total: Double = 0
    private static var worst: Double = 0
    private static var slow = 0
    private static var styling: Double = 0
    private static var page: Double = 0
    private static var layout: Double = 0
    private static var measuring = false
    private static var pressed: TimeInterval = 0

    /// Se llama cuando cambia el texto. Solo mide lo que viene de una tecla, y de una en una.
    /// En la copia de pruebas mide también lo que se escribe sin teclado (las pruebas automáticas), desde ese momento.
    static func keystroke() {
        guard !measuring else { return }
        let now = CACurrentMediaTime()
        if let event = NSApp.currentEvent, event.type == .keyDown, now - event.timestamp < 1 { pressed = event.timestamp }
        else if TestMode.on { pressed = now }
        else { return }
        measuring = true
        // Dos vueltas del bucle principal: en la primera se coloca la página, en la segunda ya se ha pintado.
        DispatchQueue.main.async { DispatchQueue.main.async { MainActor.assumeIsolated { finish() } } }
    }

    /// Lo que se ha ido en dar formato al texto y en avisar a la página, dentro de esa misma tecla.
    static func parts(styling s: Double, page p: Double) {
        guard measuring else { return }
        styling += s
        page += p
    }

    /// Lo que se ha ido en colocar las líneas del texto para saber su alto.
    static func laidOut(_ s: Double) {
        guard measuring else { return }
        layout += s
    }

    private static func finish() {
        measuring = false
        let ms = (CACurrentMediaTime() - pressed) * 1000
        guard ms >= 0, ms < 5000 else { return }
        count += 1
        total += ms
        worst = max(worst, ms)
        if ms > 50 { slow += 1 }
        if count >= 200 { flush() }
    }

    /// Apunta el resumen de lo medido (al cambiar de página, al cerrar o cada 200 teclas) y empieza de cero.
    static func flush() {
        defer { count = 0; total = 0; worst = 0; slow = 0; styling = 0; page = 0; layout = 0 }
        guard count >= 10 else { return }
        let n = Double(count)
        let mean = total / n, style = styling * 1000 / n, rest = page * 1000 / n, lines = layout * 1000 / n
        Journal.log("Escribir: \(count) teclas, media \(Int(mean)) ms (formato \(Int(style)) ms, avisar a la página \(Int(rest)) ms, colocar líneas \(Int(lines)) ms, lo demás \(Int(max(0, mean - style - rest - lines))) ms), la peor \(Int(worst)) ms, \(slow) por encima de 50 ms")
    }
}
