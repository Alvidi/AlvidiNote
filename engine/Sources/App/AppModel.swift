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
    @Published var errorMessage: String?
    @Published var expanded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expanded") ?? [])

    private var watcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: DispatchWorkItem?

    init() {
        Perf.start()
        ScrollRouter.shared.install()
        Perf.selfTestIfAsked()
        if let dir = AppSettings.dataDir { open(dir) }
        // Para pruebas y capturas: «-abrir <id>» abre directamente esa página.
        if let id = UserDefaults.standard.string(forKey: "abrir"), !id.isEmpty { route = .page(id) }
    }

    var needsSetup: Bool { store == nil }

    func open(_ dir: URL) {
        do {
            store = try Store(root: dir)
            PageIcon.filesDir = store?.filesDir
            AppSettings.dataDir = dir
            PrefsMirror.attach(dir)
            refresh()
            watch()
        } catch {
            errorMessage = "No se pudo abrir \(dir.path): \(error.localizedDescription)"
        }
    }

    func refresh() {
        let fresh = store?.list() ?? []
        defer { diskChanged.send() }
        guard fresh != pages else { return }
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
                id = try store.create(title: "Tareas", parent: parent, database: true, icon: "✅", schema: tasksSchema(), view: tasksView).meta.id
            } else {
                id = try store.create(parent: parent, database: database).meta.id
            }
        }
        if let parent { setExpanded(parent, true) }
        if navigate, let id { route = .page(id) }
        return id
    }

    func setArchived(_ id: String, _ archived: Bool) {
        guard let store else { return }
        perform { try store.update(id) { $0.meta.archived = archived } }
        if archived, route == .page(id) { route = byId[id]?.parent.map { .page($0) } ?? .home }
    }

    func deleteForever(_ id: String) {
        guard let store else { return }
        perform { try store.deleteForever(id) }
        if case .page(let current) = route, byId[current] == nil { route = .archive }
    }

    func move(_ id: String, into parent: String?) {
        guard let store, id != parent else { return }
        let last = sidebarChildren(of: parent).map(\.order).max() ?? 0
        perform { try store.update(id) { $0.meta.parent = parent; $0.meta.order = last + 1 } }
        if let parent { setExpanded(parent, true) }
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
        guard let store, id != targetId, !isDescendant(targetId, of: id), let target = byId[targetId] else { return }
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
        perform { try store.update(id) { $0.meta.parent = parent; $0.meta.order = order } }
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
