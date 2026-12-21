import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Enlaces: webs que se abren en el navegador, y carpetas o archivos del Mac que se abren en el Finder

struct LinkItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var url: String
    /// El grupo en el que está (solo las webs). Sin grupo: nil.
    var group: String? = nil

    /// Una carpeta o un archivo de este Mac (su dirección empieza por file://), no una web.
    var isLocal: Bool { url.hasPrefix("file://") }
    var path: String { URL(string: url)?.path ?? url }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    /// Dónde está, abreviado: «~/Desktop/SoftwareDep».
    var whereText: String {
        let parent = (path as NSString).deletingLastPathComponent
        return (parent as NSString).abbreviatingWithTildeInPath
    }
}

@MainActor
final class LinkStore: ObservableObject {
    @Published private(set) var links: [LinkItem] = []
    /// Las webs abiertas en el panel de al lado, cada una en su pestaña, y cuál se está viendo.
    @Published private(set) var webTabs: [WebTab] = []
    @Published var webActive: UUID?
    /// Si el panel de al lado está abierto.
    var browsing: Bool { !webTabs.isEmpty }

    /// Abre una web al lado: si ya tiene pestaña se va a ella; si no, se le hace una. Como mucho ocho a la vez
    /// (cada una es un navegador entero en memoria): al pasar, se cierra la más antigua.
    func openBeside(_ url: URL) {
        if let known = webTabs.first(where: { $0.url == url }) { webActive = known.id; return }
        let tab = WebTab(url: url)
        webTabs.append(tab)
        if webTabs.count > 8 { webTabs.removeFirst() }
        webActive = tab.id
    }

    /// Cierra una pestaña; sin argumento, el panel entero.
    func closeWeb(_ id: UUID? = nil) {
        guard let id else { webTabs = []; webActive = nil; return }
        guard let index = webTabs.firstIndex(where: { $0.id == id }) else { return }
        webTabs.remove(at: index)
        if webActive == id { webActive = webTabs.isEmpty ? nil : webTabs[min(index, webTabs.count - 1)].id }
    }
    var web: [LinkItem] { links.filter { !$0.isLocal } }
    var local: [LinkItem] { links.filter { $0.isLocal } }
    /// Los grupos de las webs, en el orden en que aparecen sus enlaces.
    var groups: [String] {
        var out: [String] = []
        for link in web { if let g = link.group, !g.isEmpty, !out.contains(g) { out.append(g) } }
        return out
    }

    /// Mete un enlace web en un grupo (nil o vacío: lo deja sin grupo).
    func setGroup(_ id: String, _ group: String?) {
        guard let i = links.firstIndex(where: { $0.id == id }), !links[i].isLocal else { return }
        let name = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard links[i].group != (name.isEmpty ? nil : name) else { return }
        links[i].group = name.isEmpty ? nil : name
        Journal.log("Enlaces: «\(links[i].title)» pasa a " + (name.isEmpty ? "sin grupo" : "«\(name)»"))
        persist()
    }

    /// Cambia el nombre de un grupo. Con el nombre vacío lo deshace: sus enlaces quedan sin grupo.
    func renameGroup(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != old else { return }
        for i in links.indices where links[i].group == old { links[i].group = name.isEmpty ? nil : name }
        Journal.log(name.isEmpty ? "Enlaces: deshace el grupo «\(old)»" : "Enlaces: el grupo «\(old)» pasa a llamarse «\(name)»")
        persist()
    }

    /// Sube cuando llega un icono nuevo, para que se repinte.
    @Published private(set) var iconRevision = 0
    private var root: URL?

    private var file: URL? { root?.appendingPathComponent("enlaces.json") }
    private var iconsDir: URL? { root?.appendingPathComponent("iconos", isDirectory: true) }

    /// Carga los enlaces de la carpeta de datos.
    func load(root: URL?) {
        Self.current = self
        self.root = root
        guard let file, let saved = Unreadable.load([LinkItem].self, from: file, what: "los enlaces") else { links = []; return }
        links = saved
        for link in links where !link.isLocal && icon(for: link) == nil { fetchIcon(for: link) }
    }

    private func persist() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(links).write(to: file, options: .atomic)
    }

    /// Acepta «gmail.com» o una dirección completa.
    nonisolated static func normalized(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            // Una web servida desde este Mac o desde la red de casa («localhost:5173», «192.168.1.20:8080») no lleva https.
            let host = text.split(whereSeparator: { ":/?#".contains($0) }).first.map(String.init)?.lowercased() ?? ""
            let local = host == "localhost" || host.hasSuffix(".local") || host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
            text = (local ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), let host = url.host, host.contains(".") || host.lowercased() == "localhost" else { return nil }
        return url
    }

    static func shortHost(_ url: String) -> String {
        let host = URL(string: url)?.host ?? url
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func save(_ link: LinkItem) {
        var item = link
        if item.title.trimmingCharacters(in: .whitespaces).isEmpty {
            item.title = item.isLocal ? (item.path as NSString).lastPathComponent : Self.shortHost(item.url)
        }
        if let i = links.firstIndex(where: { $0.id == item.id }) {
            let changedSite = URL(string: links[i].url)?.host != URL(string: item.url)?.host
            links[i] = item
            if changedSite, let icon = iconFile(for: item) { try? FileManager.default.removeItem(at: icon) }
        } else {
            links.append(item)
        }
        persist()
        if !item.isLocal, icon(for: item) == nil { fetchIcon(for: item) }
    }

    /// Lo que se suelta encima: carpetas y archivos del Finder pasan a enlaces locales; una dirección arrastrada
    /// desde el navegador, a enlace web. Devuelve si había algo que valiera.
    func accept(_ providers: [NSItemProvider], local: Bool) -> Bool {
        var took = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                took = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                        ?? (item as? String).flatMap { URL(string: $0) }
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in
                        Journal.log("Enlaces: se suelta «\(url.lastPathComponent)» desde el Finder")
                        self.addLocal(url)
                    }
                }
            } else if !local, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                took = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.scheme?.hasPrefix("http") == true else { return }
                    Task { @MainActor in
                        guard !self.links.contains(where: { $0.url == url.absoluteString }) else { return }
                        Journal.log("Enlaces: se suelta una web desde el navegador")
                        self.save(LinkItem(title: "", url: url.absoluteString))
                    }
                }
            }
        }
        return took
    }

    /// Guarda una carpeta o un archivo del Mac. Si ya estaba, no lo repite.
    /// El enlace que acaba de soltarse y ya estaba: se enciende un momento para que se vea dónde está.
    @Published var flashed: String?

    func addLocal(_ file: URL) {
        let url = file.standardizedFileURL.absoluteString
        guard file.isFileURL else { return }
        // Tampoco se repite si solo cambia la barra del final.
        func bare(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }
        if let existing = links.first(where: { bare($0.url) == bare(url) }) {
            Journal.log("Enlaces: «\(existing.title)» ya estaba; se señala dónde está")
            flash(existing.id)
            return
        }
        let item = LinkItem(title: file.lastPathComponent, url: url)
        links.append(item)
        persist()
        flash(item.id)
    }

    private func flash(_ id: String) {
        flashed = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.flashed == id { self?.flashed = nil }
        }
    }

    func delete(_ id: String) {
        Journal.log("Enlaces: quita «\(links.first { $0.id == id }?.title ?? id)»")
        if let link = links.first(where: { $0.id == id }), let icon = iconFile(for: link) { try? FileManager.default.removeItem(at: icon) }
        links.removeAll { $0.id == id }
        persist()
    }

    func move(_ id: String, by delta: Int) {
        guard let i = links.firstIndex(where: { $0.id == id }) else { return }
        // Se mueve entre los de su mismo tipo: una web no salta por encima de las carpetas.
        var j = i + delta
        while links.indices.contains(j), links[j].isLocal != links[i].isLocal { j += delta }
        guard links.indices.contains(j) else { return }
        links.swapAt(i, j)
        persist()
    }

    /// El enlace que se está arrastrando para cambiarlo de sitio.
    var draggingId: String?

    /// Pone el enlace arrastrado en el sitio del enlace sobre el que pasa (entre los de su mismo tipo).
    func reorder(_ id: String, onto target: String) {
        Journal.log("Enlaces: arrastra «\(links.first { $0.id == id }?.title ?? id)» sobre «\(links.first { $0.id == target }?.title ?? target)»")
        guard id != target, let from = links.firstIndex(where: { $0.id == id }), let to = links.firstIndex(where: { $0.id == target }),
              links[from].isLocal == links[to].isLocal else { return }
        // Soltado sobre un enlace de otro grupo, se queda en ese grupo.
        links[from].group = links[to].group
        links.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        persist()
    }

    /// Una web se abre al lado, dentro de AlvidiNote (con ⌘ pulsado, directamente en el navegador);
    /// una carpeta, en el Finder; un archivo, con su programa.
    func open(_ link: LinkItem) {
        guard let url = URL(string: link.url) else { return }
        let isWeb = !link.isLocal && ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        if isWeb, Solo.current == nil, !NSEvent.modifierFlags.contains(.command) {
            openBeside(url)
            Journal.log("Enlaces: abre «\(link.title)» al lado")
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// El almacén de esta ventana, para quien abre webs sin tenerlo a mano (el editor de texto, los accesos de un proyecto).
    static weak var current: LinkStore?

    /// Una web pulsada en cualquier parte: al lado; con ⌘ pulsado (o si no es una web), donde la abra el sistema.
    static func openWeb(_ url: URL, named name: String = "") {
        let isWeb = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        if isWeb, Solo.current == nil, let store = current, !NSEvent.modifierFlags.contains(.command) {
            store.openBeside(url)
            Journal.log(name.isEmpty ? "Abre una web al lado" : "Abre «\(name)» al lado")
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Directamente en el navegador de siempre, sin pasar por el panel.
    func openOutside(_ link: LinkItem) {
        if let url = URL(string: link.url) { NSWorkspace.shared.open(url) }
    }

    func reveal(_ link: LinkItem) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: link.path)])
    }

    // Iconos

    private func iconFile(for link: LinkItem) -> URL? { iconsDir?.appendingPathComponent(link.id) }

    /// Iconos ya leídos. Antes se leía el archivo del disco cada vez que se pintaba un enlace.
    private var iconCache: [String: NSImage] = [:]
    private var iconCacheRevision = -1

    func icon(for link: LinkItem) -> NSImage? {
        if iconCacheRevision != iconRevision { iconCache = [:]; iconCacheRevision = iconRevision }
        if let hit = iconCache[link.id] { return hit }
        let image: NSImage?
        if link.isLocal {
            // Carpetas y archivos llevan el mismo icono que en el Finder.
            image = NSWorkspace.shared.icon(forFile: link.path)
        } else if let file = iconFile(for: link), let loaded = NSImage(contentsOf: file), loaded.isValid {
            image = loaded
        } else {
            image = nil
        }
        if let image { iconCache[link.id] = image }
        return image
    }

    /// Vuelve a pedir el icono (botón derecho › Actualizar icono).
    func refreshIcon(for link: LinkItem) {
        if let file = iconFile(for: link) { try? FileManager.default.removeItem(at: file) }
        iconRevision += 1
        fetchIcon(for: link)
    }

    private static func download(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        // Algunas webs solo responden bien a un navegador de verdad.
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    /// Los iconos que la página declara en su código (<link rel="icon" href="…">), primero los grandes.
    private static func declaredIcons(in html: String, base: URL) -> [URL] {
        guard let tagRx = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        func attribute(_ name: String, in tag: String) -> String? {
            guard let rx = try? NSRegularExpression(pattern: name + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: [.caseInsensitive]),
                  let m = rx.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) else { return nil }
            for g in 1...3 where m.range(at: g).location != NSNotFound { return (tag as NSString).substring(with: m.range(at: g)) }
            return nil
        }
        var found: [(score: Int, url: URL)] = []
        let ns = html as NSString
        for m in tagRx.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            guard let rel = attribute("rel", in: tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attribute("href", in: tag)?.replacingOccurrences(of: "&amp;", with: "&"),
                  !href.hasPrefix("data:"), let url = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            var score = rel.contains("apple-touch") ? 180 : 16
            if let sizes = attribute("sizes", in: tag), let first = sizes.lowercased().split(separator: "x").first, let n = Int(first) { score = max(score, n) }
            found.append((score, url))
        }
        return found.sorted { $0.score > $1.score }.map(\.url)
    }

    private var asked: Set<String> = []

    /// Para un enlace puesto dentro de una página: si aún no tiene icono guardado, se pide (una vez).
    func ensureIcon(for link: LinkItem) {
        guard !link.isLocal, !asked.contains(link.id) else { return }
        asked.insert(link.id)
        if let file = iconFile(for: link), FileManager.default.fileExists(atPath: file.path) { return }
        fetchIcon(for: link)
    }

    /// Pide el icono a la propia web: primero los que declara la página, luego los nombres habituales.
    /// Lo guarda en la carpeta de datos.
    private func fetchIcon(for link: LinkItem) {
        guard let site = URL(string: link.url), let host = site.host, let target = iconFile(for: link), let dir = iconsDir else { return }
        let origin = "\(site.scheme ?? "https")://\(host)"
        Task {
            var candidates: [URL] = []
            if let page = await Self.download(site), let html = String(data: page, encoding: .utf8) ?? String(data: page, encoding: .isoLatin1) {
                candidates += Self.declaredIcons(in: html, base: site)
            }
            candidates += ["apple-touch-icon.png", "apple-touch-icon-precomposed.png", "favicon.ico", "favicon.png", "favicon.svg"]
                .compactMap { URL(string: origin + "/" + $0) }
            for candidate in candidates {
                guard let data = await Self.download(candidate), let image = NSImage(data: data), image.isValid, image.size.width > 1 else { continue }
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: target, options: .atomic)
                iconRevision += 1
                return
            }
            FileHandle.standardError.write(Data("Enlaces: no se encontró icono para \(host) (\(candidates.count) intentos)\n".utf8))
        }
    }
}

// MARK: - Pantalla

struct LinksScreen: View {
    /// false: las webs. true: las carpetas y archivos de este Mac.
    let local: Bool
    @EnvironmentObject var store: LinkStore
    @State private var editing: LinkDraft?
    @State private var dropping = false
    /// Grupos recién creados que todavía no tienen ningún enlace dentro.
    @State private var pending: [String] = []
    @State private var naming = false
    @State private var newName = ""
    /// El enlace que irá al grupo que se está creando (si se creó desde su menú).
    @State private var newGroupFor: String?
    private var items: [LinkItem] { local ? store.local : store.web }
    private var title: String { local ? "Enlaces locales" : "Enlaces web" }
    private var groupNames: [String] { local ? [] : store.groups + pending.filter { !store.groups.contains($0) } }

    private func grid(_ links: [LinkItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
            ForEach(links) { link in
                LinkTile(link: link, groups: groupNames, onEdit: { editing = LinkDraft(link: link, isNew: false) },
                         onNewGroup: { newGroupFor = link.id; newName = ""; naming = true })
            }
        }
    }

    /// La web que se está arrastrando cae en el hueco de un grupo (nil: sin grupo).
    private func dropLink(into group: String?) -> Bool {
        guard let id = store.draggingId else { return false }
        store.setGroup(id, group)
        store.draggingId = nil
        return true
    }

    private func createGroup() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let id = newGroupFor { store.setGroup(id, name) } else if !groupNames.contains(name) { pending.append(name) }
        newGroupFor = nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 34, weight: .bold))
                    Spacer()
                    if !local, !items.isEmpty {
                        Button { newGroupFor = nil; newName = ""; naming = true } label: { Label("Nuevo grupo", systemImage: "folder.badge.plus") }
                            .help("Un hueco con nombre para juntar varias webs")
                    }
                    Button {
                        if local { pickLocal() } else { editing = LinkDraft(link: LinkItem(title: "", url: ""), isNew: true) }
                    } label: {
                        Label(local ? "Añadir carpeta" : "Añadir web", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                }
                .padding(.top, 48)
                Text(local ? "Las carpetas de tus proyectos. Al pulsar una se abre en el Finder. Para añadirlas, arrástralas aquí."
                           : "Tus webs a mano. Al pulsar una se abre aquí al lado; con ⌘ pulsado, en tu navegador. Arrástralas para ordenarlas o cambiarlas de grupo.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 24)
                if items.isEmpty {
                    Text(local ? "Todavía no hay ninguna. Arrastra aquí la carpeta de un proyecto desde el Finder."
                               : "Todavía no hay ninguna. Añade la primera, por ejemplo tu correo.").foregroundStyle(.tertiary)
                }
                if groupNames.isEmpty {
                    grid(items)
                } else {
                    // Con grupos: cada uno en su hueco, y arriba lo que aún no tiene grupo.
                    let loose = items.filter { ($0.group ?? "").isEmpty }
                    VStack(alignment: .leading, spacing: 26) {
                        if !loose.isEmpty {
                            GroupSection(name: nil, empty: false, onDropHere: { dropLink(into: nil) }) { grid(loose) }
                        }
                        ForEach(groupNames, id: \.self) { name in
                            let inside = items.filter { $0.group == name }
                            GroupSection(name: name, empty: inside.isEmpty,
                                         onRename: { new in
                                             pending = pending.map { $0 == name ? new : $0 }.filter { !$0.isEmpty }
                                             store.renameGroup(name, to: new)
                                         },
                                         onRemove: { pending.removeAll { $0 == name }; store.renameGroup(name, to: "") },
                                         onDropHere: { dropLink(into: name) }) { grid(inside) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
            .frame(maxWidth: .infinity, minHeight: 400, alignment: .top)
        }
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.green, lineWidth: 2).padding(10).allowsHitTesting(false) }
        }
        .onDrop(of: local ? [UTType.fileURL] : [UTType.url], isTargeted: $dropping) { providers in
            store.accept(providers, local: local)
        }
        .navigationTitle(title)
        .sheet(item: $editing) { LinkEditor(draft: $0).environmentObject(store) }
        .alert("Nuevo grupo", isPresented: $naming) {
            TextField("Nombre del grupo", text: $newName)
            Button("Crear", action: createGroup)
            Button("Cancelar", role: .cancel) { newGroupFor = nil }
        } message: {
            Text(newGroupFor == nil ? "Después arrastra dentro las webs que quieras." : "La web pasará a este grupo.")
        }
    }

    private func pickLocal() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Añadir"
        panel.message = "Elige las carpetas (o archivos) que quieres tener a mano."
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { store.addLocal($0) }
    }
}

/// Un grupo con su nombre encima (se cambia con doble clic) y sus cosas debajo; soltar algo en su hueco lo mete en él.
/// Sin nombre es el hueco de «sin grupo». Lo usan igual Enlaces web y los periódicos de Prensa.
struct GroupSection<Content: View>: View {
    let name: String?
    let empty: Bool
    var hint = "Arrastra aquí las webs de este grupo."
    var removeHelp = "Deshacer el grupo: sus webs quedan sin grupo"
    var onRename: (String) -> Void = { _ in }
    var onRemove: () -> Void = {}
    /// Se ha soltado algo en el hueco del grupo (no encima de otra ficha). Devuelve si se ha aceptado.
    var onDropHere: () -> Bool = { false }
    @ViewBuilder let content: () -> Content
    @State private var editing = false
    @State private var text = ""
    @State private var hover = false
    @State private var targeted = false
    @FocusState private var focused: Bool

    private func commit() {
        guard editing else { return }
        editing = false
        let fresh = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fresh.isEmpty, fresh != name { onRename(fresh) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let name {
                    if editing {
                        TextField("Nombre del grupo", text: $text)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                            .focused($focused)
                            .onSubmit(commit)
                            .onExitCommand { editing = false }
                            .onAppear { DispatchQueue.main.async { focused = true } }
                            .onClickOutside { commit() }
                    } else {
                        Text(name).font(.title3.weight(.semibold))
                            .onTapGesture(count: 2) { text = name; editing = true }
                            .help("Doble clic para cambiar el nombre")
                    }
                } else {
                    Text("Sin grupo").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                }
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                if name != nil, !editing {
                    Button { text = name ?? ""; editing = true } label: { Image(systemName: "pencil").font(.caption) }
                        .buttonStyle(.borderless).help("Cambiar el nombre del grupo").opacity(hover ? 1 : 0)
                    Button(action: onRemove) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                        .buttonStyle(.borderless).help(removeHelp).opacity(hover ? 1 : 0)
                }
            }
            if empty {
                Text(hint).font(.callout).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            } else {
                content()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.green.opacity(targeted ? 0.10 : 0)))
        .padding(-8)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        // Soltar algo en el hueco (no encima de otra ficha) lo mete en este grupo.
        .onDrop(of: [UTType.text], isTargeted: $targeted) { _ in onDropHere() }
    }
}

/// El icono de un enlace: el de la web, el del Finder, o la inicial sobre el verde de la app.
struct LinkIcon: View {
    let link: LinkItem
    let size: CGFloat
    @EnvironmentObject var store: LinkStore

    var body: some View {
        Group {
            if let image = store.icon(for: link) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                ZStack {
                    Theme.green.opacity(0.85)
                    Text(String(link.title.prefix(1)).uppercased()).font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: link.isLocal ? 0 : size * 0.23))
    }
}

/// Un enlace con aspecto de app: su icono, su nombre y su dirección.
private struct LinkTile: View {
    let link: LinkItem
    var groups: [String] = []
    let onEdit: () -> Void
    var onNewGroup: () -> Void = {}
    @EnvironmentObject var store: LinkStore
    @State private var hover = false

    /// La carpeta ya no está donde se guardó (se movió o se borró).
    private var missing: Bool { link.isLocal && !link.exists }
    private var subtitle: String {
        if missing { return "No se encuentra" }
        return link.isLocal ? link.whereText : LinkStore.shortHost(link.url)
    }

    var body: some View {
        let _ = store.iconRevision
        // No es un botón a propósito: un botón se queda el ratón y no dejaría arrastrar para reordenar.
        VStack(spacing: 8) {
            LinkIcon(link: link, size: 56)
            // El nombre entero, en las líneas que haga falta: nada de puntos suspensivos.
            Text(link.title).font(.callout.weight(.medium)).lineLimit(3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Text(subtitle).font(.caption).foregroundStyle(missing ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.secondary)).lineLimit(1).truncationMode(.head)
        }
        .opacity(missing ? 0.6 : 1)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover ? 0.08 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.green, lineWidth: store.flashed == link.id ? 2 : 0))
        .animation(.easeInOut(duration: 0.25), value: store.flashed)
        .pressGlow(12)
        .contentShape(Rectangle())
        .onTapGesture { store.open(link) }
        .reorderable(link, in: store)
        .onHover { hover = $0 }
        .help(link.isLocal ? link.path : link.url)
        .contextMenu {
            if link.isLocal {
                Button { store.open(link) } label: { Label("Abrir", systemImage: "folder") }
                Button { store.reveal(link) } label: { Label("Mostrar en el Finder", systemImage: "magnifyingglass") }
                Button { onEdit() } label: { Label("Cambiar el nombre", systemImage: "pencil") }
            } else {
                Button { store.open(link) } label: { Label("Abrir al lado", systemImage: "rectangle.righthalf.inset.filled") }
                Button { store.openOutside(link) } label: { Label("Abrir en tu navegador", systemImage: "safari") }
                Button { onEdit() } label: { Label("Editar", systemImage: "pencil") }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.isLocal ? link.path : link.url, forType: .string)
            } label: { Label(link.isLocal ? "Copiar la ruta" : "Copiar la dirección", systemImage: "doc.on.doc") }
            if !link.isLocal { Button { store.refreshIcon(for: link) } label: { Label("Actualizar icono", systemImage: "arrow.clockwise") } }
            if !link.isLocal {
                Menu {
                    ForEach(groups, id: \.self) { name in
                        Button { store.setGroup(link.id, name) } label: {
                            if link.group == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                    if !groups.isEmpty { Divider() }
                    if link.group != nil { Button("Sin grupo") { store.setGroup(link.id, nil) } }
                    Button("Nuevo grupo…") { onNewGroup() }
                } label: { Label("Mover al grupo", systemImage: "folder") }
            }
            Divider()
            Button { store.move(link.id, by: -1) } label: { Label("Mover antes", systemImage: "arrow.left") }
            Button { store.move(link.id, by: 1) } label: { Label("Mover después", systemImage: "arrow.right") }
            Divider()
            Button(role: .destructive) { store.delete(link.id) } label: { Label(link.isLocal ? "Quitar de aquí" : "Eliminar", systemImage: "trash") }
        }
    }
}

/// Los enlaces en Inicio: una fila de iconos para abrirlos de un clic.
struct HomeLinks: View {
    let local: Bool
    @EnvironmentObject var store: LinkStore
    @EnvironmentObject var model: AppModel
    @State private var dropping = false
    /// El grupo de webs que se ve en Inicio (vacío: todos).
    @AppStorage("enlacesGrupo") private var groupRaw = ""

    var body: some View {
        let _ = store.iconRevision
        let all = local ? store.local : store.web
        let groups = local ? [] : store.groups
        let group = groups.contains(groupRaw) ? groupRaw : ""
        let items = group.isEmpty ? all : all.filter { $0.group == group }
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(local ? "Enlaces locales" : "Enlaces web").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ver todos") { model.route = local ? .localLinks : .links }.buttonStyle(.borderless)
                }
                // Con grupos, se elige cuál ver; igual que los periódicos de Prensa.
                if !groups.isEmpty {
                    ChipFlow(spacing: 6) {
                        NewsChip(title: "Todos", selected: group.isEmpty, small: true) { groupRaw = "" }
                        ForEach(groups, id: \.self) { name in
                            NewsChip(title: name, selected: group == name, small: true) { groupRaw = name }
                        }
                    }
                }
                row(items)
            }
            .homeBlock()
            // Igual que en su sección: se puede soltar aquí una carpeta del Finder (o una web del navegador).
            .overlay {
                if dropping { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green, lineWidth: 2).allowsHitTesting(false) }
            }
            .onDrop(of: local ? [UTType.fileURL] : [UTType.url], isTargeted: $dropping) { providers in
                store.accept(providers, local: local)
            }
        }
    }

    private func row(_ items: [LinkItem]) -> some View {
        AdaptiveGrid(minimum: 84, spacing: 10) {
            ForEach(items) { link in
                VStack(spacing: 6) {
                    LinkIcon(link: link, size: 42)
                    Text(link.title).font(.caption).lineLimit(3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.green, lineWidth: store.flashed == link.id ? 2 : 0))
                .animation(.easeInOut(duration: 0.25), value: store.flashed)
                .pressGlow(10)
                .contentShape(Rectangle())
                .onTapGesture { store.open(link) }
                .reorderable(link, in: store)
                .help(link.isLocal ? link.path : link.url)
            }
        }
    }
}

struct LinkDraft: Identifiable {
    let id = UUID()
    var link: LinkItem
    let isNew: Bool
}

private struct LinkEditor: View {
    @EnvironmentObject var store: LinkStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: LinkDraft
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if draft.link.isLocal {
                Text("Cambiar el nombre").font(.title2.weight(.semibold))
                Form {
                    TextField("Nombre", text: $draft.link.title, prompt: Text("Si lo dejas vacío, se usa el de la carpeta"))
                }
                Text(draft.link.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Solo cambia el nombre que se ve aquí, no el de la carpeta.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(draft.isNew ? "Añadir web" : "Editar web").font(.title2.weight(.semibold))
                Form {
                    TextField("Dirección", text: $draft.link.url, prompt: Text("mail.google.com"))
                    TextField("Nombre", text: $draft.link.title, prompt: Text("Si lo dejas vacío, se usa el de la web"))
                    if !store.groups.isEmpty {
                        Picker("Grupo", selection: Binding(get: { draft.link.group ?? "" }, set: { draft.link.group = $0.isEmpty ? nil : $0 })) {
                            Text("Sin grupo").tag("")
                            ForEach(store.groups, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    if draft.link.isLocal { store.save(draft.link); dismiss(); return }
                    guard let url = LinkStore.normalized(draft.link.url) else {
                        message = "Esa dirección no parece una web. Prueba con algo como «gmail.com»."
                        return
                    }
                    var link = draft.link
                    link.url = url.absoluteString
                    store.save(link)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(Theme.green)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: Reordenar arrastrando

/// Al pasar un enlace arrastrado por encima de otro, se cambian de sitio al momento.
private struct LinkDropDelegate: DropDelegate {
    let target: LinkItem
    let store: LinkStore

    // El sistema llama a estas funciones en el hilo principal.
    func validateDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated { store.draggingId != nil }
    }

    func dropEntered(info: DropInfo) {
        MainActor.assumeIsolated {
            guard let dragging = store.draggingId, dragging != target.id else { return }
            withAnimation(.easeOut(duration: 0.15)) { store.reorder(dragging, onto: target.id) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated { store.draggingId = nil }
        return true
    }
}

extension View {
    /// Deja coger este enlace y soltarlo en el sitio de otro, en Inicio o en su pantalla.
    @MainActor
    func reorderable(_ link: LinkItem, in store: LinkStore) -> some View {
        self
            .onDrag {
                store.draggingId = link.id
                return NSItemProvider(object: ("alvidinote-enlace:" + link.id) as NSString)
            }
            .onDrop(of: [UTType.text], delegate: LinkDropDelegate(target: link, store: store))
    }
}
