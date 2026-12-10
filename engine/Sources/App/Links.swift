import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Enlaces: webs que se abren en el navegador, y carpetas o archivos del Mac que se abren en el Finder

struct LinkItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var url: String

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
    var web: [LinkItem] { links.filter { !$0.isLocal } }
    var local: [LinkItem] { links.filter { $0.isLocal } }
    /// Sube cuando llega un icono nuevo, para que se repinte.
    @Published private(set) var iconRevision = 0
    private var root: URL?

    private var file: URL? { root?.appendingPathComponent("enlaces.json") }
    private var iconsDir: URL? { root?.appendingPathComponent("iconos", isDirectory: true) }

    /// Carga los enlaces de la carpeta de datos.
    func load(root: URL?) {
        self.root = root
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([LinkItem].self, from: data) else { links = []; return }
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
    static func normalized(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, host.contains(".") else { return nil }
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
    func addLocal(_ file: URL) {
        let url = file.standardizedFileURL.absoluteString
        guard file.isFileURL, !links.contains(where: { $0.url == url }) else { return }
        links.append(LinkItem(title: file.lastPathComponent, url: url))
        persist()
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
        links.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        persist()
    }

    /// Una web se abre en el navegador; una carpeta, en el Finder; un archivo, con su programa.
    func open(_ link: LinkItem) {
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
    private var items: [LinkItem] { local ? store.local : store.web }
    private var title: String { local ? "Enlaces locales" : "Enlaces web" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 34, weight: .bold))
                    Spacer()
                    Button {
                        if local { pickLocal() } else { editing = LinkDraft(link: LinkItem(title: "", url: ""), isNew: true) }
                    } label: {
                        Label(local ? "Añadir carpeta" : "Añadir web", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                }
                .padding(.top, 48)
                Text(local ? "Las carpetas de tus proyectos. Al pulsar una se abre en el Finder. Para añadirlas, arrástralas aquí."
                           : "Tus webs a mano. Al pulsar una se abre en tu navegador.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 24)
                if items.isEmpty {
                    Text(local ? "Todavía no hay ninguna. Arrastra aquí la carpeta de un proyecto desde el Finder."
                               : "Todavía no hay ninguna. Añade la primera, por ejemplo tu correo.").foregroundStyle(.tertiary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(items) { link in
                        LinkTile(link: link, onEdit: { editing = LinkDraft(link: link, isNew: false) })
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
    let onEdit: () -> Void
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
                Button { store.open(link) } label: { Label("Abrir en el navegador", systemImage: "safari") }
                Button { onEdit() } label: { Label("Editar", systemImage: "pencil") }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.isLocal ? link.path : link.url, forType: .string)
            } label: { Label(link.isLocal ? "Copiar la ruta" : "Copiar la dirección", systemImage: "doc.on.doc") }
            if !link.isLocal { Button { store.refreshIcon(for: link) } label: { Label("Actualizar icono", systemImage: "arrow.clockwise") } }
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

    var body: some View {
        let _ = store.iconRevision
        let items = local ? store.local : store.web
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(local ? "Enlaces locales" : "Enlaces web").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ver todos") { model.route = local ? .localLinks : .links }.buttonStyle(.borderless)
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
