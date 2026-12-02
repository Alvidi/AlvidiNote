import SwiftUI
import AppKit

enum Route: Hashable {
    case home, archive
    case page(String)
}

/// Estado global de la app: el almacén abierto, la lista de páginas y la navegación.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var store: Store?
    @Published private(set) var pages: [PageMeta] = []
    @Published var route: Route? = .home
    /// Sube cada vez que algo cambia en disco (por la app o desde fuera, p. ej. una IA por MCP).
    @Published private(set) var revision = 0
    @Published var showSearch = false
    @Published var errorMessage: String?
    @Published var expanded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expanded") ?? [])

    private var watcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: DispatchWorkItem?

    init() {
        if let dir = AppSettings.dataDir { open(dir) }
        // Para pruebas y capturas: «-abrir <id>» abre directamente esa página.
        if let id = UserDefaults.standard.string(forKey: "abrir"), !id.isEmpty { route = .page(id) }
    }

    var needsSetup: Bool { store == nil }

    func open(_ dir: URL) {
        do {
            store = try Store(root: dir)
            AppSettings.dataDir = dir
            refresh()
            watch()
        } catch {
            errorMessage = "No se pudo abrir \(dir.path): \(error.localizedDescription)"
        }
    }

    func refresh() {
        pages = store?.list() ?? []
        revision += 1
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

    // MARK: Consultas

    var byId: [String: PageMeta] { Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// Hijos visibles en la barra lateral (sin archivadas ni filas de bases de datos).
    func sidebarChildren(of id: String?) -> [PageMeta] {
        let map = byId
        if let id, map[id]?.isDatabase == true { return [] }
        return pages.filter { p in
            guard !p.archived else { return false }
            let parent = p.parent.flatMap { map[$0] != nil ? $0 : nil }
            return parent == id
        }.sorted { $0.order != $1.order ? $0.order < $1.order : $0.created < $1.created }
    }

    func isHidden(_ id: String) -> Bool {
        let map = byId
        var cur: String? = id
        var seen = Set<String>()
        while let c = cur, !seen.contains(c) {
            seen.insert(c)
            guard let p = map[c] else { return false }
            if p.archived { return true }
            cur = p.parent
        }
        return false
    }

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
    func createPage(parent: String? = nil, database: Bool = false, navigate: Bool = true) -> String? {
        guard let store else { return nil }
        var id: String?
        perform { id = try store.create(parent: parent, database: database).meta.id }
        if let parent { setExpanded(parent, true) }
        if navigate, let id { route = .page(id) }
        return id
    }

    func setArchived(_ id: String, _ archived: Bool) {
        guard let store else { return }
        perform { try store.update(id) { $0.meta.archived = archived } }
        if archived, route == .page(id) { route = byId[id]?.parent.map { .page($0) } ?? .home }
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
