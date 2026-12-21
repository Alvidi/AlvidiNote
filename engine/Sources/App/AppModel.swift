import SwiftUI
import AppKit
import Combine

/// Lo que pasa mientras se arrastra una página en la barra lateral. Va aparte del modelo para que
/// mover el ratón solo repinte la barra lateral, no la página abierta ni el resto de la app.
@MainActor
final class SidebarDragState: ObservableObject {
    @Published var dragging: String?
    @Published var dropTarget: SidebarDrop?
}

enum Route: Hashable {
    case home, archive, calendar, links, localLinks, invest, notes, news, settings
    case page(String)
}

/// Estado global de la app: el almacén abierto, la lista de páginas y la navegación.
/// Lo que se quiere mover con «Mover a…».
struct MoveRequest: Identifiable { let id: String }

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var store: Store?
    /// Todas las páginas. No es @Published a propósito: `refresh()` decide cuándo merece repintar.
    private(set) var pages: [PageMeta] = []
    // Índices que se rehacen una vez por cambio, en vez de recalcularse en cada fila que se pinta.
    private(set) var byId: [String: PageMeta] = [:]
    private var childIndex: [String: [PageMeta]] = [:]
    private var rootPages: [PageMeta] = []
    private var hiddenIds: Set<String> = []
    /// Páginas a la vista (ni archivadas ni dentro de algo archivado), de la más reciente a la más antigua.
    private(set) var recentPages: [PageMeta] = []
    let drag = SidebarDragState()
    /// Avisa de que algo cambió en disco. Las páginas abiertas lo escuchan para recargarse sin repintar nada más.
    let diskChanged = PassthroughSubject<Void, Never>()
    @Published var route: Route? = .home {
        didSet {
            if let r = route, tabs.indices.contains(activeTab) { tabs[activeTab] = r }
            if let r = route, r != oldValue { TypingTiming.flush(); Journal.log("Abre: " + name(of: r)); PageTiming.started = CACurrentMediaTime() }
            guard !walkingHistory, let r = route, r != oldValue else { return }
            history = Array(history.prefix(historyIndex + 1)) + [r]
            if history.count > 100 { history.removeFirst(history.count - 100) }
            historyIndex = history.count - 1
        }
    }
    // Pestañas: cada una recuerda dónde está.
    @Published private(set) var tabs: [Route] = [.home]
    @Published private(set) var activeTab = 0

    func newTab(_ route: Route = .home) {
        tabs.append(route)
        activeTab = tabs.count - 1
        self.route = route
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index), index != activeTab else { return }
        activeTab = index
        route = tabs[index]
    }

    /// Atajos que no caben en los menús: los de Notion y los que sí existen en un teclado español,
    /// donde «[» y «]» no se pueden pulsar junto a ⌘.
    private func installExtraShortcuts() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            let handled: Bool = MainActor.assumeIsolated {
                guard !self.needsSetup, event.window?.attachedSheet == nil else { return false }
                if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "p" { self.showSearch = true; return true }
                if flags == [.control, .command], event.keyCode == 123, self.canGoBack { self.goBack(); return true }
                if flags == [.control, .command], event.keyCode == 124, self.canGoForward { self.goForward(); return true }
                return false
            }
            return handled ? nil : event
        }
    }

    /// La pestaña de al lado, dando la vuelta al llegar al final.
    func stepTab(_ delta: Int) {
        guard tabs.count > 1 else { return }
        selectTab((activeTab + delta + tabs.count) % tabs.count)
    }

    func closeTab(_ index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        tabs.remove(at: index)
        if index < activeTab { activeTab -= 1 }
        activeTab = min(activeTab, tabs.count - 1)
        route = tabs[activeTab]
    }

    /// Icono y nombre de lo que enseña una pestaña.
    func label(for route: Route) -> (symbol: String, emoji: String?, title: String) {
        switch route {
        case .home: return ("house", nil, "Inicio")
        case .archive: return ("archivebox", nil, "Archivo")
        case .calendar: return ("calendar", nil, "Calendario")
        case .links: return ("link", nil, "Enlaces web")
        case .localLinks: return ("folder", nil, "Enlaces locales")
        case .invest: return ("chart.line.uptrend.xyaxis", nil, "Inversiones")
        case .notes: return ("note.text", nil, "Notas rápidas")
        case .news: return ("newspaper", nil, "Prensa")
        case .settings: return ("gearshape", nil, "Opciones")
        case .page(let id):
            guard let meta = byId[id] else { return ("doc.text", nil, "Página") }
            let emoji = meta.emoji
            return (meta.isDatabase ? "tablecells" : "doc.text", emoji, meta.displayTitle)
        }
    }

    // Historial de navegación (atrás / adelante)
    @Published private(set) var history: [Route] = [.home]
    @Published private(set) var historyIndex = 0
    private var walkingHistory = false
    @Published var showSearch = false
    @Published var errorMessage: String? { didSet { if let errorMessage { Journal.log("ERROR a la vista: " + errorMessage) } } }

    /// Cómo se llama una pantalla, para el diario.
    private func name(of route: Route) -> String {
        switch route {
        case .home: return "Inicio"
        case .archive: return "Archivo"
        case .calendar: return "Calendario"
        case .links: return "Enlaces web"
        case .localLinks: return "Enlaces locales"
        case .invest: return "Inversiones"
        case .notes: return "Notas rápidas"
        case .news: return "Prensa"
        case .settings: return "Opciones"
        case .page(let id): return "página " + title(id)
        }
    }

    /// «Título [id]», para el diario.
    func title(_ id: String?) -> String {
        guard let id else { return "(raíz)" }
        return "«" + (byId[id]?.displayTitle ?? "?") + "» [" + id + "]"
    }
    @Published var expanded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expanded") ?? [])

    private var watcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: DispatchWorkItem?

    init() {
        ScrollRouter.shared.install()
        if Solo.current == nil { installExtraShortcuts() }
        if let dir = AppSettings.dataDir { open(dir) }
        // Para pruebas y capturas: «-abrir <id>» abre directamente esa página.
        if let id = UserDefaults.standard.string(forKey: "abrir"), !id.isEmpty { route = .page(id) }
        // Solo en la copia de medir: abre sola unas páginas y apunta cuánto tarda cada una (ver MedirAbrir.swift).
        OpenBench.startIfAsked(self)
    }

    var needsSetup: Bool { store == nil }

    func open(_ dir: URL) {
        do {
            store = try Store(root: dir)
            PageIcon.filesDir = store?.filesDir
            AppSettings.dataDir = dir
            PrefsMirror.attach(dir)
            Journal.attach(dir)
            Journal.log(Solo.current.map { "— Programa aparte abierto: \($0.title) —" } ?? "— AlvidiNote abierta —")
            refresh()
            moveProjectsIntoBlocks()
            watch()
        } catch {
            errorMessage = "No se pudo abrir \(dir.path): \(error.localizedDescription)"
        }
    }

    func refresh() {
        store?.forgetRecent()
        let fresh = store?.list() ?? []
        // Si nada ha cambiado en el disco, no se avisa: cada aviso hace que las páginas abiertas vuelvan a mirarse.
        guard fresh != pages else { return }
        defer { diskChanged.send() }
        // Mientras escribes, cada guardado solo cambia la fecha de «modificado» de esa página. Eso no altera
        // nada de lo que se ve con una página abierta, así que no se repinta la app entera por ello.
        let onlyStamps = fresh.count == pages.count && zip(fresh, pages).allSatisfy { a, b in
            var c = a
            c.updated = b.updated
            return c == b
        }
        var quiet = false
        if onlyStamps, case .page = route { quiet = true }
        if !quiet { objectWillChange.send() }
        // Enlaces entre páginas: títulos cambiados y archivos que releer («Enlazan aquí»), en segundo plano.
        PageLinks.shared.pagesChanged(self, old: byId, new: fresh)
        pages = fresh
        reindex()
    }

    private func reindex() {
        byId = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var hidden = Set<String>()
        for page in pages {
            var cur: String? = page.id
            var seen = Set<String>()
            while let c = cur, !seen.contains(c), let p = byId[c] {
                if p.archived || hidden.contains(c) { hidden.insert(page.id); break }
                seen.insert(c)
                cur = p.parent
            }
        }
        hiddenIds = hidden
        var children: [String: [PageMeta]] = [:]
        var roots: [PageMeta] = []
        // `pages` ya viene ordenada, así que cada lista de hijos sale en su orden.
        for page in pages where !page.archived {
            if let parent = page.parent, let owner = byId[parent] {
                if !owner.isDatabase { children[parent, default: []].append(page) }
            } else {
                roots.append(page)
            }
        }
        childIndex = children
        rootPages = roots
        recentPages = pages.filter { !hidden.contains($0.id) }.sorted { $0.updated > $1.updated }
    }

    private func watch() {
        watcher?.cancel()
        guard let store else { return }
        let fd = Darwin.open(store.pagesDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.pendingRefresh?.cancel()
            let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.refresh() } }
            self.pendingRefresh = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    // MARK: Atrás / adelante

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex < history.count - 1 }

    func goBack() { walk(-1) }
    func goForward() { walk(1) }

    private func walk(_ delta: Int) {
        var i = historyIndex + delta
        // Salta páginas que ya no existen
        while history.indices.contains(i) {
            if case .page(let id) = history[i], byId[id] == nil { i += delta; continue }
            break
        }
        guard history.indices.contains(i) else { return }
        historyIndex = i
        walkingHistory = true
        route = history[i]
        walkingHistory = false
    }

    // MARK: Consultas

    /// Hijos visibles en la barra lateral (sin archivadas ni filas de bases de datos).
    func sidebarChildren(of id: String?) -> [PageMeta] {
        guard let id else { return rootPages }
        return childIndex[id] ?? []
    }

    /// Archivada, o dentro de algo archivado.
    func isHidden(_ id: String) -> Bool { hiddenIds.contains(id) }

    func path(of id: String) -> [PageMeta] {
        let map = byId
        var out: [PageMeta] = []
        var cur = map[id]?.parent
        var seen = Set<String>()
        while let c = cur, !seen.contains(c), let p = map[c] { seen.insert(c); out.insert(p, at: 0); cur = p.parent }
        return out
    }

    // MARK: Fechas conectadas al calendario

    private static let dayOnly: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    /// Las filas con fecha de las bases de datos que el usuario ha conectado al calendario.
    func linkedEvents() -> (events: [CalEvent], tags: [CalTag]) {
        var events: [CalEvent] = []
        var tags: [CalTag] = []
        for db in pages where db.isDatabase && !db.archived && !isHidden(db.id) {
            guard let prop = db.view?.calendar, db.schema?.contains(where: { $0.id == prop && $0.type == .date }) == true else { continue }
            let tag = "pagina:" + db.id
            tags.append(CalTag(id: tag, name: db.displayTitle, color: Theme.green, account: "AlvidiNote", editable: false))
            for row in pages where row.parent == db.id && !row.archived {
                guard let text = row.props?[prop]?.display, let day = Self.dayOnly.date(from: String(text.prefix(10))) else { continue }
                var event = CalEvent(start: day, end: day)
                event.id = "pagina|" + row.id
                event.title = (row.emoji.map { $0 + " " } ?? "") + row.displayTitle
                event.allDay = true
                event.tag = tag
                event.page = row.id
                event.shownOn = day
                events.append(event)
            }
        }
        return (events, tags)
    }

    // MARK: Acciones

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
        refresh()
    }

    @discardableResult
    func createPage(parent: String? = nil, database: Bool = false, budget: Bool = false, tasks: Bool = false, whiteboard: Bool = false, navigate: Bool = true) -> String? {
        guard let store else { return nil }
        var id: String?
        perform {
            if budget {
                id = try store.create(title: "Cuentas", parent: parent, database: true, icon: "💶", schema: budgetSchema(), view: budgetView).meta.id
            } else if whiteboard {
                let page = try store.create(title: "Pizarra", parent: parent, icon: "🎨")
                // Una pizarra pide sitio: nace a todo lo ancho (se cambia en el menú ···).
                id = try store.update(page.meta.id) { $0.meta.type = "pizarra"; $0.meta.wide = true }.meta.id
            } else if tasks {
                id = try store.create(title: "Tablero", parent: parent, database: true, icon: "✅", schema: tasksSchema(), view: tasksView).meta.id
            } else {
                id = try store.create(parent: parent, database: database).meta.id
            }
            // Lo creado dentro de una página queda también puesto en su texto, al final, para que se vea al abrirla.
            if let id, let parent, let host = byId[parent], !host.isDatabase, !host.isWhiteboard {
                let isBase = database || budget || tasks
                let mark = isBase ? "<!-- base:\(id) -->" : "<!-- pagina:\(id) -->"
                try store.update(parent) { page in
                    let old = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Varias subpáginas seguidas van juntas; una base de datos va en su propio bloque.
                    let glue = old.isEmpty ? "" : (!isBase && old.hasSuffix("-->") && (old.components(separatedBy: "\n").last ?? "").hasPrefix("<!-- pagina:") ? "\n" : "\n\n")
                    page.content = old + glue + mark
                }
            }
        }
        Journal.log("Crea " + (database ? "base de datos" : budget ? "cuentas" : tasks ? "tablero" : whiteboard ? "pizarra" : "página")
                    + " " + (id ?? "(no se creó)") + " dentro de " + title(parent))
        if let parent { setExpanded(parent, true) }
        lastCreated = (id != nil && parent != nil) ? (id!, parent!, Date()) : nil
        if navigate, let id { route = .page(id) }
        return id
    }

    /// Lo último que se creó dentro de una página: «Deshacer» en esa página lo retira (va al Archivo).
    @Published private(set) var lastCreated: (id: String, parent: String, at: Date)?

    func undoLastCreation() {
        guard let made = lastCreated, let store else { return }
        lastCreated = nil
        Journal.log("Deshace la creación de " + title(made.id))
        perform {
            try store.update(made.id) { $0.meta.archived = true }
            try store.update(made.parent) { page in
                let kept = page.content.components(separatedBy: "\n").filter { !$0.contains("pagina:\(made.id)") && !$0.contains("base:\(made.id)") }
                page.content = kept.joined(separator: "\n")
            }
        }
    }

    /// Lo que eran «proyectos» pasa a ser una página normal con todo dentro de su texto: sus enlaces, cada uno como
    /// un bloque, en dos cubos lado a lado; los tableros que tuviera sueltos, y «Editado hace poco». Una vez por página.
    func moveProjectsIntoBlocks() {
        guard let store else { return }
        var changed = false
        for meta in pages {
            guard let accesos = meta.accesos, let page = try? store.get(meta.id) else { continue }
            func cube(_ title: String, _ list: [ProjectAccess]) -> String {
                (["<!-- cubo: \(title) -->"] + (list.isEmpty ? [] : [list.map { Segments.linkLine($0.name, $0.target) }.joined(separator: "\n")]) + ["<!-- /cubo -->"]).joined(separator: "\n\n")
            }
            let local = cube("Enlaces locales", accesos.filter { !$0.isWeb })
            let web = cube("Enlaces web", accesos.filter(\.isWeb))
            var content = page.content
            let hadLocal = content.contains("<!-- widget:enlaces-locales -->"), hadWeb = content.contains("<!-- widget:enlaces-web -->")
            content = content.replacingOccurrences(of: "<!-- widget:enlaces-locales -->", with: local)
                             .replacingOccurrences(of: "<!-- widget:enlaces-web -->", with: web)
            var head: [String] = []
            if !hadLocal && !hadWeb && !accesos.isEmpty { head.append("<!-- fila -->\n\n" + local + "\n\n" + web + "\n\n<!-- /fila -->") }
            if meta.widgets != true {
                for db in pages where db.parent == meta.id && db.isDatabase && !db.archived && !content.contains("base:\(db.id) ") {
                    head.append("<!-- base:\(db.id) -->")
                }
                head.append("<!-- widget:recientes -->")
            }
            let top = head.joined(separator: "\n\n")
            let body = content.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try? store.update(meta.id) { p in
                p.content = top.isEmpty ? body : (body.isEmpty ? top : top + "\n\n" + body)
                p.meta.accesos = nil
                p.meta.widgets = true
            }
            Journal.log("Pasa los enlaces de " + title(meta.id) + " a bloques dentro de la página")
            changed = true
        }
        if changed { refresh() }
    }

    /// Marca una página con un color en la barra lateral (o se lo quita).
    func setColor(_ id: String, _ name: String?) {
        guard let store else { return }
        perform { try store.update(id) { $0.meta.color = name } }
    }

    func setArchived(_ id: String, _ archived: Bool) {
        guard let store else { return }
        Journal.log((archived ? "Archiva " : "Restaura del Archivo ") + title(id))
        perform { try store.update(id) { $0.meta.archived = archived } }
        if archived, route == .page(id) { route = byId[id]?.parent.map { .page($0) } ?? .home }
    }

    func deleteForever(_ id: String) {
        guard let store else { return }
        Journal.log("Elimina para siempre " + title(id))
        perform { try store.deleteForever(id) }
        if case .page(let current) = route, byId[current] == nil { route = .archive }
    }

    /// La página (o base de datos) para la que se está eligiendo un sitio nuevo con «Mover a…».
    @Published var moving: MoveRequest?

    /// Lleva una página o una base de datos a otra página (nil: a la raíz). Además de cambiarla de padre, la
    /// quita del texto de la página donde estaba colocada y la coloca al final de la nueva, para que se vea allí.
    func move(_ id: String, into parent: String?) {
        guard let store, id != parent, let page = byId[id] else { return }
        if let parent, isDescendant(parent, of: id) {
            Journal.log("Mover " + title(id) + " dentro de " + title(parent) + ": rechazado (es una de sus subpáginas)")
            return
        }
        let old = page.parent
        guard old != parent else { return }
        Journal.log("Mueve " + title(id) + " dentro de " + title(parent))
        let last = sidebarChildren(of: parent).map(\.order).max() ?? 0
        let mark = page.isDatabase ? "<!-- base:\(id) -->" : "<!-- pagina:\(id) -->"
        perform {
            if let old, let host = byId[old], !host.isDatabase {
                try store.update(old) { $0.content = Self.removing(id, from: $0.content) }
            }
            try store.update(id) { $0.meta.parent = parent; $0.meta.order = last + 1 }
            if let parent, let host = byId[parent], !host.isDatabase, !host.isWhiteboard {
                try store.update(parent) { target in
                    let text = Self.removing(id, from: target.content).trimmingCharacters(in: .whitespacesAndNewlines)
                    target.content = text.isEmpty ? mark : text + "\n\n" + mark
                }
            }
        }
        diskChanged.send()
        if let parent { setExpanded(parent, true) }
    }

    /// Cambia el nombre de una página desde fuera de ella (la barra lateral).
    func rename(_ id: String, to title: String) {
        guard let store, let page = byId[id], page.title != title else { return }
        Journal.log("Cambia el nombre de " + self.title(id))
        perform { try store.update(id) { $0.meta.title = title } }
        diskChanged.send()
    }

    /// Duplica una página o una base de datos con todo lo que lleva dentro (subpáginas, filas, bases de datos).
    /// La copia queda justo debajo de la original. Devuelve su id.
    @discardableResult
    func duplicate(_ id: String) -> String? {
        guard let store, let source = byId[id] else { return nil }
        var made: String?
        perform {
            let copy = try duplicate(id, into: source.parent, top: true, store: store)
            made = copy
            guard let parent = source.parent, let host = byId[parent], !host.isDatabase, !host.isWhiteboard else { return }
            let mark = source.isDatabase ? "<!-- base:\(copy) -->" : "<!-- pagina:\(copy) -->"
            try store.update(parent) { page in
                var lines = page.content.components(separatedBy: "\n")
                if let i = lines.firstIndex(where: {
                    let t = $0.trimmingCharacters(in: .whitespaces)
                    return t.hasPrefix("<!-- pagina:\(id) ") || t.hasPrefix("<!-- base:\(id) ")
                }) {
                    lines.insert(contentsOf: source.isDatabase ? ["", mark] : [mark], at: i + 1)
                    page.content = lines.joined(separator: "\n")
                } else {
                    let text = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    page.content = text.isEmpty ? mark : text + "\n\n" + mark
                }
            }
        }
        Journal.log("Duplica " + title(id) + (made == nil ? " (no se pudo)" : ""))
        diskChanged.send()
        return made
    }

    private func duplicate(_ id: String, into parent: String?, top: Bool, store: Store) throws -> String {
        let page = try store.get(id)
        let fresh = try store.create(title: page.meta.title + (top ? " (copia)" : ""), parent: parent, database: page.meta.isDatabase,
                                     icon: page.meta.icon, content: "", props: page.meta.props, schema: page.meta.schema, view: page.meta.view)
        let newId = fresh.meta.id
        var content = page.content
        for kid in store.children(of: id) {
            let kidCopy = try duplicate(kid.id, into: newId, top: false, store: store)
            content = content.replacingOccurrences(of: "pagina:\(kid.id) ", with: "pagina:\(kidCopy) ")
                .replacingOccurrences(of: "base:\(kid.id) ", with: "base:\(kidCopy) ")
        }
        _ = try store.update(newId) { copy in
            copy.content = content
            copy.meta.type = page.meta.type
            copy.meta.schema = page.meta.schema
            copy.meta.view = page.meta.view
            copy.meta.props = page.meta.props
            copy.meta.cover = page.meta.cover
            copy.meta.wide = page.meta.wide
            copy.meta.color = page.meta.color
            copy.meta.widgets = page.meta.widgets
            copy.meta.order = top ? page.meta.order + 0.5 : page.meta.order
        }
        return newId
    }

    /// Lleva a otra página un trozo de contenido (un bloque arrastrado hasta ella en la barra lateral): se pone
    /// al final de su texto. Las subpáginas y bases de datos que vayan dentro pasan a colgar de esa página.
    func send(markdown: String, adopting children: [String], to target: String) {
        guard let store, let host = byId[target], !host.isDatabase, !host.isWhiteboard else { return }
        Journal.log("Lleva un bloque a " + title(target))
        perform {
            try store.update(target) { page in
                let text = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
                page.content = text.isEmpty ? markdown : text + "\n\n" + markdown
            }
            let last = sidebarChildren(of: target).map(\.order).max() ?? 0
            for (index, child) in children.enumerated() where byId[child] != nil && child != target && !isDescendant(target, of: child) {
                try store.update(child) { $0.meta.parent = target; $0.meta.order = last + Double(index + 1) }
            }
        }
        diskChanged.send()
        setExpanded(target, true)
    }

    /// Quita del texto de una página las líneas que colocan ahí esa subpágina o base de datos.
    static func removing(_ id: String, from content: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: id)
        guard let line = try? NSRegularExpression(pattern: "^[ \\t]*<!-- (pagina|base):" + escaped + "( [a-z_]+)? -->[ \\t]*\\n?", options: [.anchorsMatchLines]) else { return content }
        return line.stringByReplacingMatches(in: content, range: NSRange(location: 0, length: (content as NSString).length), withTemplate: "")
    }

    func shift(_ id: String, by delta: Int) {
        guard let store, let page = byId[id] else { return }
        let siblings = sidebarChildren(of: page.parent.flatMap { byId[$0] != nil ? $0 : nil })
        guard let i = siblings.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard siblings.indices.contains(j) else { return }
        let a = siblings[i], b = siblings[j]
        perform {
            try store.update(a.id) { $0.meta.order = b.order }
            try store.update(b.id) { $0.meta.order = a.order == b.order ? a.order + Double(delta) * -0.5 : a.order }
        }
    }

    func isDescendant(_ id: String, of ancestor: String) -> Bool {
        let map = byId
        var cur: String? = id
        var seen = Set<String>()
        while let c = cur, !seen.contains(c) {
            if c == ancestor { return true }
            seen.insert(c)
            cur = map[c]?.parent
        }
        return false
    }

    /// Coloca una página encima, dentro o debajo de otra (arrastrar en la barra lateral).
    func place(_ id: String, relativeTo targetId: String, zone: DropZone) {
        guard let store, id != targetId, !isDescendant(targetId, of: id), let target = byId[targetId] else {
            Journal.log("Colocar " + title(id) + " junto a " + title(targetId) + ": rechazado (es ella misma o una de sus subpáginas)")
            return
        }
        Journal.log("Coloca " + title(id) + (zone == .inside ? " dentro de " : zone == .before ? " encima de " : " debajo de ") + title(targetId))
        if zone == .inside {
            move(id, into: targetId)
            return
        }
        let parent = target.parent.flatMap { byId[$0] != nil ? $0 : nil }
        let siblings = sidebarChildren(of: parent).filter { $0.id != id }
        guard let idx = siblings.firstIndex(where: { $0.id == targetId }) else { return }
        let before: PageMeta? = zone == .before ? (idx > 0 ? siblings[idx - 1] : nil) : target
        let after: PageMeta? = zone == .before ? target : (idx + 1 < siblings.count ? siblings[idx + 1] : nil)
        let order: Double
        switch (before, after) {
        case let (b?, a?): order = (b.order + a.order) / 2
        case let (b?, nil): order = b.order + 1
        case let (nil, a?): order = a.order - 1
        default: order = 1
        }
        let old = byId[id]?.parent.flatMap { byId[$0] != nil ? $0 : nil }
        guard old != parent else {
            perform { try store.update(id) { $0.meta.parent = parent; $0.meta.order = order } }
            return
        }
        // Cambia de página: como con «Mover a…», su línea sale del texto de la página de antes (para que allí no
        // siga enlazada) y entra en el de la nueva, junto a la página que tiene al lado.
        let mark = byId[id]?.isDatabase == true ? "<!-- base:\(id) -->" : "<!-- pagina:\(id) -->"
        PageDoc.flushAll()
        perform {
            if let old, let host = byId[old], !host.isDatabase {
                try store.update(old) { $0.content = Self.removing(id, from: $0.content) }
            }
            try store.update(id) { $0.meta.parent = parent; $0.meta.order = order }
            if let parent, let host = byId[parent], !host.isDatabase, !host.isWhiteboard {
                try store.update(parent) { $0.content = Self.inserting(mark, of: id, beside: targetId, before: zone == .before, in: $0.content) }
            }
        }
        diskChanged.send()
    }

    /// Pone en el texto de una página la línea que coloca ahí una subpágina o base de datos: junto a la de la página
    /// que va a su lado (encima o debajo de ella); si esa no está en el texto, al final.
    static func inserting(_ mark: String, of id: String, beside neighbour: String, before: Bool, in content: String) -> String {
        let text = removing(id, from: content)
        var lines = text.components(separatedBy: "\n")
        let isNeighbour: (String) -> Bool = { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("<!-- pagina:\(neighbour) ") || t.hasPrefix("<!-- base:\(neighbour) ")
        }
        guard let i = lines.firstIndex(where: isNeighbour) else {
            let kept = text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            return kept.isEmpty ? mark : kept + "\n\n" + mark
        }
        // Dos subpáginas seguidas van juntas, sin línea en blanco; una base de datos va en su propio bloque.
        let together = mark.hasPrefix("<!-- pagina:") && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("<!-- pagina:")
        let piece = together ? [mark] : (before ? [mark, ""] : ["", mark])
        lines.insert(contentsOf: piece, at: before ? i : i + 1)
        return lines.joined(separator: "\n")
    }

    func setExpanded(_ id: String, _ value: Bool) {
        if value { expanded.insert(id) } else { expanded.remove(id) }
        UserDefaults.standard.set(Array(expanded), forKey: "expanded")
    }

    // MARK: Carpeta de datos

    func moveData(toParent parent: URL) {
        guard let store else { return }
        let dest = parent.appendingPathComponent(AppSettings.dataFolderName, isDirectory: true)
        let fm = FileManager.default
        if dest.standardizedFileURL.path.hasPrefix(store.root.standardizedFileURL.path) {
            errorMessage = "Elige una carpeta que no esté dentro de la actual."; return
        }
        if fm.fileExists(atPath: dest.path), !((try? fm.contentsOfDirectory(atPath: dest.path)) ?? []).isEmpty {
            errorMessage = "Ya existe \(dest.path) con contenido. Elige otra carpeta."; return
        }
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) } // vacía
            try fm.moveItem(at: store.root, to: dest)
            open(dest)
        } catch {
            errorMessage = "No se pudieron mover los datos: \(error.localizedDescription). No se ha perdido nada: siguen en \(store.root.path)."
        }
    }
}
