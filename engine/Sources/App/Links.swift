import SwiftUI
import AppKit

// MARK: - Enlaces: webs guardadas que se abren en el navegador

struct LinkItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var url: String
}

@MainActor
final class LinkStore: ObservableObject {
    @Published private(set) var links: [LinkItem] = []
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
        for link in links where icon(for: link) == nil { fetchIcon(for: link) }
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
        if item.title.trimmingCharacters(in: .whitespaces).isEmpty { item.title = Self.shortHost(item.url) }
        if let i = links.firstIndex(where: { $0.id == item.id }) {
            let changedSite = URL(string: links[i].url)?.host != URL(string: item.url)?.host
            links[i] = item
            if changedSite, let icon = iconFile(for: item) { try? FileManager.default.removeItem(at: icon) }
        } else {
            links.append(item)
        }
        persist()
        if icon(for: item) == nil { fetchIcon(for: item) }
    }

    func delete(_ id: String) {
        if let link = links.first(where: { $0.id == id }), let icon = iconFile(for: link) { try? FileManager.default.removeItem(at: icon) }
        links.removeAll { $0.id == id }
        persist()
    }

    func move(_ id: String, by delta: Int) {
        guard let i = links.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard links.indices.contains(j) else { return }
        links.swapAt(i, j)
        persist()
    }

    func open(_ link: LinkItem) {
        if let url = URL(string: link.url) { NSWorkspace.shared.open(url) }
    }

    // Iconos

    private func iconFile(for link: LinkItem) -> URL? { iconsDir?.appendingPathComponent(link.id) }

    func icon(for link: LinkItem) -> NSImage? {
        guard let file = iconFile(for: link), let image = NSImage(contentsOf: file), image.isValid else { return nil }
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
    @EnvironmentObject var store: LinkStore
    @State private var editing: LinkDraft?
    @AppStorage("enlacesAncho") private var wide = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Enlaces").font(.system(size: 34, weight: .bold))
                    Spacer()
                    Button { editing = LinkDraft(link: LinkItem(title: "", url: ""), isNew: true) } label: { Label("Añadir enlace", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.green)
                }
                .padding(.top, 48)
                Text("Tus webs a mano. Al pulsar una se abre en tu navegador.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 24)
                if store.links.isEmpty {
                    Text("Todavía no hay ninguno. Añade el primero, por ejemplo tu correo.").foregroundStyle(.tertiary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(store.links) { link in
                        LinkTile(link: link, onEdit: { editing = LinkDraft(link: link, isNew: false) })
                    }
                }
            }
            .frame(maxWidth: wide ? .infinity : 860, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Enlaces")
        .toolbar { ToolbarItem { WidthButton(wide: $wide) } }
        .sheet(item: $editing) { LinkEditor(draft: $0).environmentObject(store) }
    }
}

/// Un enlace con aspecto de app: su icono, su nombre y su dirección.
private struct LinkTile: View {
    let link: LinkItem
    let onEdit: () -> Void
    @EnvironmentObject var store: LinkStore
    @State private var hover = false

    var body: some View {
        let _ = store.iconRevision
        Button { store.open(link) } label: {
            VStack(spacing: 8) {
                Group {
                    if let image = store.icon(for: link) {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    } else {
                        // Sin icono: la inicial sobre el verde de la app.
                        ZStack {
                            Theme.green.opacity(0.85)
                            Text(String(link.title.prefix(1)).uppercased()).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 13))
                Text(link.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(LinkStore.shortHost(link.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover ? 0.08 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(link.url)
        .contextMenu {
            Button { store.open(link) } label: { Label("Abrir en el navegador", systemImage: "safari") }
            Button { onEdit() } label: { Label("Editar", systemImage: "pencil") }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
            } label: { Label("Copiar la dirección", systemImage: "doc.on.doc") }
            Button { store.refreshIcon(for: link) } label: { Label("Actualizar icono", systemImage: "arrow.clockwise") }
            Divider()
            Button { store.move(link.id, by: -1) } label: { Label("Mover antes", systemImage: "arrow.left") }
            Button { store.move(link.id, by: 1) } label: { Label("Mover después", systemImage: "arrow.right") }
            Divider()
            Button(role: .destructive) { store.delete(link.id) } label: { Label("Eliminar", systemImage: "trash") }
        }
    }
}

/// Los enlaces en Inicio: una fila de iconos para abrirlos de un clic.
struct HomeLinks: View {
    @EnvironmentObject var store: LinkStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        let _ = store.iconRevision
        if !store.links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Enlaces").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ver todos") { model.route = .links }.buttonStyle(.borderless)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    ForEach(store.links) { link in
                        Button { store.open(link) } label: {
                            VStack(spacing: 6) {
                                Group {
                                    if let image = store.icon(for: link) {
                                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                                    } else {
                                        ZStack {
                                            Theme.green.opacity(0.85)
                                            Text(String(link.title.prefix(1)).uppercased()).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                                        }
                                    }
                                }
                                .frame(width: 42, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(link.title).font(.caption).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(link.url)
                    }
                }
            }
            .homeBlock()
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
            Text(draft.isNew ? "Añadir enlace" : "Editar enlace").font(.title2.weight(.semibold))
            Form {
                TextField("Dirección", text: $draft.link.url, prompt: Text("mail.google.com"))
                TextField("Nombre", text: $draft.link.title, prompt: Text("Si lo dejas vacío, se usa el de la web"))
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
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
