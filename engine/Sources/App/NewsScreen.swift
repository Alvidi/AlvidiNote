import SwiftUI
import AppKit
import ImageIO

// MARK: Pantalla

struct NewsScreen: View {
    @EnvironmentObject var store: NewsStore
    @State private var managing = false
    /// El grupo elegido (vacío: todos). Lo comparte el bloque de Inicio.
    @AppStorage("prensaGrupo") private var groupRaw = ""
    /// El periódico elegido para leer solo de él (vacío: ninguno). También lo comparte Inicio.
    @AppStorage("prensaPeriodico") private var sourceRaw = ""
    /// Se ha bajado lo bastante como para perder de vista la cabecera: sale el botón flotante de «lo último».
    @State private var scrolledFar = false

    private var group: String { store.groups.contains(groupRaw) ? groupRaw : "" }
    private var source: String { store.sources.contains { $0.name == sourceRaw } ? sourceRaw : "" }

    /// «Todas» y un botón por grupo. Para leer solo un periódico se le hace su propio grupo.
    /// Sin desplazamiento de lado: lo que no cabe en una fila baja a la siguiente.
    private var chips: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipFlow(spacing: 8) {
                // Elegir un grupo suelta el periódico suelto, y al revés: se lee de una cosa o de la otra.
                NewsChip(title: "Todas", selected: group.isEmpty && source.isEmpty) { groupRaw = ""; sourceRaw = "" }
                ForEach(store.groups, id: \.self) { name in
                    NewsChip(title: name, selected: group == name && source.isEmpty) { groupRaw = name; sourceRaw = "" }
                }
                NewsSourcePicker()
                Button { managing = true } label: {
                    Label("Periódicos", systemImage: "square.grid.2x2").font(.callout)
                        .padding(.horizontal, 10).frame(height: 28)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Tus periódicos: añadirlos, quitarlos y ordenarlos en grupos")
            }
            Divider()
        }
    }

    var body: some View {
        let names = !source.isEmpty ? Set([source]) : (group.isEmpty ? Set<String>() : store.names(inGroup: group))
        let shown = names.isEmpty ? store.items : store.items.filter { names.contains($0.source) }
        // «Tus periódicos» es una pantalla propia, igual que Enlaces web, no una ventanita encima.
        if managing {
            NewsSourcesScreen(onClose: { managing = false }, onRead: { name in groupRaw = ""; sourceRaw = name; managing = false })
        } else {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Prensa").font(.system(size: 34, weight: .bold))
                        Spacer()
                        // Las herramientas de la sección, juntas en una pastilla en vez de sueltas.
                        HStack(spacing: 2) {
                            if Solo.current == nil {
                                SoloButton(kind: .news).frame(width: 30, height: 26)
                                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 14)
                            }
                            Button { latest(proxy) } label: {
                                Group {
                                    if store.loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                                }
                                .frame(width: 30, height: 26).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Actualizar").disabled(store.loading || store.sources.isEmpty)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.top, 48)
                .id("prensa-arriba")
                // Avisa (solo al cruzar el umbral) de si la cabecera ya no se ve.
                .background(GeometryReader { geo in
                    Color.clear.preference(key: NewsTopKey.self, value: geo.frame(in: .named("prensa")).maxY < -200)
                })

                if store.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Añade las webs que quieras leer (periódicos, revistas, blogs) y aquí verás sus noticias, de la más reciente a la más antigua.")
                            .foregroundStyle(.secondary)
                        Button { managing = true } label: { Label("Añadir un periódico", systemImage: "plus") }
                            .buttonStyle(.borderedProminent).tint(Theme.green)
                    }
                } else if store.items.isEmpty, !store.loading {
                    Text("Todavía no hay noticias que enseñar. Pulsa actualizar dentro de un momento.").foregroundStyle(.secondary)
                }
                if !store.sources.isEmpty { chips }
                if !store.items.isEmpty, shown.isEmpty {
                    Text((source.isEmpty ? "Este grupo" : "«\(source)»") + " no ha publicado nada ni hoy ni ayer.").foregroundStyle(.secondary)
                }
                // A todo lo ancho, en las columnas que quepan. Perezosa: solo se montan las noticias a la vista.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 560), spacing: 18, alignment: .top)], alignment: .leading, spacing: 18) {
                    ForEach(shown) { item in NewsCard(item: item).id(item.id) }
                }
                // Al abrir o cerrar el panel de lectura cambia el ancho: la rejilla se recoloca desde cero.
                .id(store.reading == nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
        }
        .coordinateSpace(name: "prensa")
        .onPreferenceChange(NewsTopKey.self) { far in if far != scrolledFar { withAnimation(.easeOut(duration: 0.15)) { scrolledFar = far } } }
        // Con la lista muy bajada, un botón a mano para volver arriba con lo último, sin tener que subir.
        .overlay(alignment: .bottomTrailing) {
            if scrolledFar {
                Button { latest(proxy) } label: {
                    HStack(spacing: 6) {
                        if store.loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.up") }
                        Text("Lo último")
                    }
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(20)
                .help("Subir arriba y actualizar")
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        // Al abrir o cerrar el panel la rejilla cambia de ancho y se recoloca: la lista vuelve a la noticia
        // que se ha abierto (o a la que se estaba leyendo), para no perder por dónde se iba.
        .onChange(of: store.reading?.id) { old, new in
            guard (old == nil) != (new == nil), let target = new ?? old else { return }
            DispatchQueue.main.async { proxy.scrollTo(target, anchor: .center) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { proxy.scrollTo(target, anchor: .center) }
        }
        }
        .pullToRefresh("prensa") { await store.refresh() }
        .navigationTitle("Prensa")
        .onAppear { store.refreshIfStale() }
        }
    }

    /// Actualiza y sube arriba, a lo más reciente.
    private func latest(_ proxy: ScrollViewProxy) {
        Journal.log("Prensa: sube arriba y actualiza")
        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("prensa-arriba", anchor: .top) }
        guard !store.loading, !store.sources.isEmpty else { return }
        Task {
            await store.refresh()
            // Al llegar noticias nuevas la lista crece por arriba: se vuelve a colocar al principio.
            proxy.scrollTo("prensa-arriba", anchor: .top)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let when = store.lastUpdate { parts.append("Actualizado " + relativeDate(isoString(when))) }
        if !store.failed.isEmpty { parts.append("No se ha podido leer: " + store.failed.joined(separator: ", ")) }
        let quiet = store.quiet.sorted()
        if !quiet.isEmpty { parts.append("⚠︎ Sin noticias desde antes de ayer: " + quiet.joined(separator: ", ")) }
        return parts.isEmpty ? "Las últimas noticias de tus periódicos." : parts.joined(separator: " · ")
    }
}

/// ¿Se ha perdido de vista la cabecera de Prensa?
private struct NewsTopKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private let isoOut: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

private func isoString(_ date: Date) -> String { isoOut.string(from: date) }

/// «hace 5 min», o nada si la noticia no trae fecha.
private func newsAge(_ item: NewsItem) -> String {
    item.dated && item.date != .distantPast ? relativeDate(isoString(item.date)) : ""
}

/// «· hace 5 min» junto al nombre del periódico. Si la noticia viene de una portada, la hora se busca en su página.
struct NewsStamp: View {
    let item: NewsItem
    var font: Font = .caption
    @State private var found: Date?

    var body: some View {
        let age: String = {
            if item.dated { return newsAge(item) }
            guard let found else { return "" }
            return relativeDate(isoString(found))
        }()
        Text(age.isEmpty ? "" : "· " + age)
            .font(font).foregroundStyle(.secondary).lineLimit(1)
            .task(id: item.id) {
                guard !item.dated, let link = item.link else { return }
                found = await NewsImages.shared.published(ofArticle: link)
            }
    }
}

struct NewsChip: View {
    let title: String
    let selected: Bool
    /// Más discreto: los periódicos, cuando encima van los grupos.
    var small = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Text(title)
            .font((small ? Font.caption : Font.callout).weight(selected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, small ? 10 : 12).frame(height: small ? 24 : 28)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Theme.green : Color.primary.opacity(hover ? 0.12 : 0.07)))
            .pressGlow(small ? 12 : 14)
            .contentShape(Capsule())
            .onTapGesture(perform: action)
            .onHover { hover = $0 }
    }
}

/// «Un periódico»: para leer solo de uno. Es un botón más de la fila; al pulsarlo sale la lista de periódicos,
/// ordenada por grupos. Con uno elegido enseña su nombre en verde y una ✕ para volver a leer de todos.
struct NewsSourcePicker: View {
    var small = false
    @EnvironmentObject var store: NewsStore
    @AppStorage("prensaPeriodico") private var sourceRaw = ""
    @State private var hover = false

    private var picked: String { store.sources.contains { $0.name == sourceRaw } ? sourceRaw : "" }
    /// Los periódicos por grupos, y al final los que no tienen ninguno.
    private var sections: [(title: String, names: [String])] {
        var out = store.groups.map { group in (group, store.sources.filter { $0.group == group }.map(\.name).sorted()) }
        let loose = store.sources.filter { ($0.group ?? "").isEmpty }.map(\.name).sorted()
        if !loose.isEmpty { out.append((out.isEmpty ? "" : "Sin grupo", loose)) }
        return out.map { (title: $0.0, names: $0.1) }
    }

    var body: some View {
        let on = !picked.isEmpty
        HStack(spacing: 4) {
            Menu {
                Picker("Periódico", selection: $sourceRaw) {
                    Text("Todos los periódicos").tag("")
                    ForEach(sections, id: \.title) { section in
                        Section(section.title) {
                            ForEach(section.names, id: \.self) { name in
                                Text(store.failed.contains(name) || store.quiet.contains(name) ? name + "  ⚠︎" : name).tag(name)
                            }
                        }
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "newspaper").font(.system(size: small ? 10 : 11))
                    Text(on ? picked : "Un periódico").lineLimit(1)
                    if !on { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.6) }
                }
                .font((small ? Font.caption : Font.callout).weight(on ? .semibold : .regular))
                .foregroundStyle(on ? Color.white : Color.primary)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            if on {
                Button { sourceRaw = "" } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.white.opacity(0.9))
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Volver a leer de todos")
            }
        }
        .padding(.leading, small ? 10 : 12).padding(.trailing, on ? 6 : (small ? 10 : 12))
        .frame(height: small ? 24 : 28)
        .background(Capsule().fill(on ? Theme.green : Color.primary.opacity(hover ? 0.12 : 0.07)))
        .onHover { hover = $0 }
        .help(on ? "Leyendo solo \(picked)" : "Leer solo de un periódico")
    }
}

/// Una fila de botones que, cuando no caben a lo ancho, siguen en la línea de abajo.
struct ChipFlow: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(y: CGFloat, height: CGFloat, items: [(Int, CGFloat, CGSize)])] {
        var out: [(y: CGFloat, height: CGFloat, items: [(Int, CGFloat, CGSize)])] = []
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        var current: [(Int, CGFloat, CGSize)] = []
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                out.append((y, height, current))
                y += height + spacing
                x = 0; height = 0; current = []
            }
            current.append((index, x, size))
            x += size.width + spacing
            height = max(height, size.height)
        }
        if !current.isEmpty { out.append((y, height, current)) }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let all = rows(subviews, width: width)
        return CGSize(width: width, height: (all.last.map { $0.y + $0.height }) ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in rows(subviews, width: bounds.width) {
            for (index, x, size) in row.items {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
            }
        }
    }
}

/// Una noticia: foto grande, de dónde viene y cuándo, titular y un par de líneas.
private struct NewsCard: View {
    let item: NewsItem
    @EnvironmentObject var store: NewsStore
    @State private var hover = false
    @State private var lead = ""

    private var blurb: String { item.summary.isEmpty ? lead : item.summary }

    private var headline: some View {
        Text(item.title).font(.system(size: 18, weight: .semibold)).multilineTextAlignment(.leading)
            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Titular y, debajo, los renglones de entradilla que quepan.
    private func text(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            headline
            if lines > 0, !blurb.isEmpty {
                Text(blurb).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .lineLimit(lines).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    var body: some View {
        Button {
            store.reading = item
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Todas las tarjetas miden lo mismo: foto (o su hueco) y un bloque de texto de alto fijo.
                // El hueco que deja un titular corto se llena con la entradilla; si no cabe, no se pone.
                NewsPhoto(url: item.image, article: item.image == nil ? item.link : nil, maxPixels: 1240)
                    .frame(maxWidth: .infinity)
                    .frame(height: 210)
                    .clipped()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text(item.source).font(.caption.weight(.semibold)).foregroundStyle(Theme.green).lineLimit(1)
                        NewsStamp(item: item)
                    }
                    ViewThatFits(in: .vertical) {
                        text(lines: 4)
                        text(lines: 3)
                        text(lines: 2)
                        text(lines: 1)
                        text(lines: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 96, alignment: .topLeading)
                    .clipped()
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: item.id) {
                    guard item.summary.isEmpty, let link = item.link else { return }
                    lead = await NewsImages.shared.lead(ofArticle: link)
                }
            }
            .background(Color.primary.opacity(hover ? 0.07 : 0.04))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) { if hover { NewsDots(item: item).padding(8) } }
        .onHover { hover = $0 }
        .contextMenu { NewsItemMenu(item: item) }
    }
}

/// Lo que se puede hacer con una noticia sin abrirla: sale con el botón derecho y con los tres puntos.
private struct NewsItemMenu: View {
    let item: NewsItem
    @EnvironmentObject var store: NewsStore
    @EnvironmentObject var links: LinkStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button("Leer aquí") { store.reading = item }
        Button("Abrir en el navegador") { if let link = item.link { NSWorkspace.shared.open(link) } }
        Button("Copiar el enlace") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.id, forType: .string)
        }
        Divider()
        if links.web.contains(where: { $0.url == item.id }) {
            Button("Ya está en Enlaces web") {}.disabled(true)
        } else {
            Button("Guardar en Enlaces web") {
                links.save(LinkItem(title: item.title, url: item.id))
                Journal.log("Prensa: guarda una noticia en Enlaces web")
            }
        }
        Button("Guardar como página") {
            Task { @MainActor in
                var article: NewsArticle?
                if let link = item.link { article = await NewsFeed.article(link) }
                if let id = await NewsSaver.page(item, article: article, into: nil, model: model) {
                    Journal.log("Prensa: guarda una noticia como página")
                    model.route = .page(id)
                }
            }
        }
    }
}

/// Los tres puntos de una noticia, al pasar el ratón.
private struct NewsDots: View {
    let item: NewsItem

    var body: some View {
        Menu { NewsItemMenu(item: item) } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 22))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.black.opacity(0.55))
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Opciones de la noticia")
    }
}

/// Guarda una noticia como una página del cuaderno: titular, texto, foto y el enlace al original.
enum NewsSaver {
    @MainActor
    static func page(_ item: NewsItem, article: NewsArticle?, into parent: String?, model: AppModel) async -> String? {
        guard let store = model.store else { return nil }
        let photo = item.image ?? article?.image
        var lines: [String] = []
        if let photo, let (data, _) = try? await URLSession.shared.data(from: photo), NSImage(data: data) != nil,
           let name = try? store.saveAttachment(data: data, name: "noticia." + (photo.pathExtension.isEmpty ? "jpg" : photo.pathExtension)) {
            lines.append("![](\(name))")
        }
        lines.append("**\(item.source)** · [Ver la noticia original](\(item.id))")
        if !item.summary.isEmpty { lines.append("*" + item.summary.replacingOccurrences(of: "*", with: "") + "*") }
        for block in article?.blocks ?? [] { lines.append(block.heading ? "## " + block.text : block.text) }
        let page = try? store.create(title: item.title, parent: parent, icon: "📰", content: lines.joined(separator: "\n\n"))
        model.refresh()
        if let parent { model.setExpanded(parent, true) }
        return page?.meta.id
    }
}

/// Tus periódicos, ordenados en columnas: una por grupo. Se arrastran de una a otra.
/// «Tus periódicos»: una pantalla como la de Enlaces web. Cada periódico es una ficha con su icono; se ordenan en
/// grupos arrastrándolos, y al pulsar uno se lee solo ese.
private struct NewsSourcesScreen: View {
    let onClose: () -> Void
    /// Volver a Prensa leyendo solo este periódico.
    let onRead: (String) -> Void
    @EnvironmentObject var store: NewsStore
    @State private var address = ""
    @State private var message = ""
    @State private var searching = false
    /// Grupos recién creados que todavía no tienen ningún periódico dentro.
    @State private var pending: [String] = []
    @State private var naming = false
    @State private var newName = ""
    /// El periódico que irá al grupo que se está creando (si se creó desde su menú).
    @State private var newGroupFor: String?
    /// El periódico que se está arrastrando.
    @State private var dragging: String?
    @FocusState private var addressFocused: Bool

    private var groupNames: [String] { store.groups + pending.filter { !store.groups.contains($0) } }

    private func createGroup() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let id = newGroupFor { store.setGroup(id, name) } else if !groupNames.contains(name) { pending.append(name) }
        newGroupFor = nil
    }

    private func drop(into group: String?) -> Bool {
        guard let id = dragging else { return false }
        store.setGroup(id, group)
        dragging = nil
        return true
    }

    private func grid(_ list: [NewsSource]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
            ForEach(list) { source in
                NewsSourceTile(source: source, groups: groupNames,
                               onOpen: { onRead(source.name) },
                               onDrag: { dragging = source.id },
                               onNewGroup: { newGroupFor = source.id; newName = ""; naming = true })
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: onClose) { Label("Prensa", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Volver a las noticias")
                    .padding(.top, 22)
                HStack(alignment: .firstTextBaseline) {
                    Text("Periódicos").font(.system(size: 34, weight: .bold))
                    Spacer()
                    if !store.sources.isEmpty {
                        Button { newGroupFor = nil; newName = ""; naming = true } label: { Label("Nuevo grupo", systemImage: "folder.badge.plus") }
                            .help("Un hueco con nombre para juntar varios periódicos")
                    }
                    Button { addressFocused = true } label: { Label("Añadir periódico", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.green)
                }
                .padding(.top, 6)
                Text("Las webs de las que lees noticias. Al pulsar una, lees solo esa. Arrástralas para cambiarlas de grupo.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 16)
                HStack {
                    TextField("Pega aquí la web de un periódico, por ejemplo marca.com", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .focused($addressFocused)
                        .onSubmit(addAddress)
                    if searching { ProgressView().controlSize(.small) }
                    Button("Añadir", action: addAddress).disabled(searching || address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .frame(maxWidth: 620)
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red).padding(.top, 4) }
                Text("Vale la dirección principal: AlvidiNote busca sola dónde publica sus noticias. Si alguna no se deja, busca «RSS de» y el nombre de la web y pega esa dirección.")
                    .font(.caption).foregroundStyle(.tertiary).padding(.top, 4).padding(.bottom, 24)
                if store.sources.isEmpty {
                    Text("Todavía no hay ninguno. Añade el primero arriba.").foregroundStyle(.tertiary)
                }
                if groupNames.isEmpty {
                    grid(store.sources)
                } else {
                    // Con grupos: cada uno en su hueco, y arriba lo que aún no tiene grupo.
                    let loose = store.sources.filter { ($0.group ?? "").isEmpty }
                    VStack(alignment: .leading, spacing: 26) {
                        if !loose.isEmpty {
                            GroupSection(name: nil, empty: false, onDropHere: { drop(into: nil) }) { grid(loose) }
                        }
                        ForEach(groupNames, id: \.self) { name in
                            let inside = store.sources.filter { $0.group == name }
                            GroupSection(name: name, empty: inside.isEmpty,
                                         hint: "Arrastra aquí los periódicos de este grupo.",
                                         removeHelp: "Deshacer el grupo: sus periódicos quedan sin grupo",
                                         onRename: { new in
                                             guard !groupNames.contains(new) else { return }
                                             pending = pending.map { $0 == name ? new : $0 }
                                             store.renameGroup(name, to: new)
                                         },
                                         onRemove: { pending.removeAll { $0 == name }; store.renameGroup(name, to: "") },
                                         onDropHere: { drop(into: name) }) { grid(inside) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
            .frame(maxWidth: .infinity, minHeight: 400, alignment: .top)
        }
        .navigationTitle("Periódicos")
        .alert("Nuevo grupo", isPresented: $naming) {
            TextField("Nombre del grupo", text: $newName)
            Button("Crear", action: createGroup)
            Button("Cancelar", role: .cancel) { newGroupFor = nil }
        } message: {
            Text(newGroupFor == nil ? "Después arrastra dentro los periódicos que quieras." : "El periódico pasará a este grupo.")
        }
    }

    private func addAddress() {
        let text = address
        guard !searching, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        message = ""
        Task {
            let problem = await store.add(address: text)
            searching = false
            if let problem { message = problem } else { address = "" }
        }
    }
}

/// Un periódico con aspecto de app, igual que un enlace web: su icono, su nombre y su dirección.
private struct NewsSourceTile: View {
    let source: NewsSource
    let groups: [String]
    let onOpen: () -> Void
    let onDrag: () -> Void
    let onNewGroup: () -> Void
    @EnvironmentObject var store: NewsStore
    @EnvironmentObject var links: LinkStore
    @State private var hover = false

    /// La web del periódico, sacada de la dirección de sus noticias («feeds.elpais.com/…» → «elpais.com»).
    private var site: String {
        guard let host = URL(string: source.feed)?.host else { return source.feed }
        var parts = host.split(separator: ".").map(String.init)
        if parts.count > 2, ["feeds", "feed", "rss", "www", "api", "e00-"].contains(parts[0]) { parts.removeFirst() }
        return parts.joined(separator: ".")
    }

    /// El icono se busca y se guarda con el mismo sistema que los de Enlaces web.
    private var asLink: LinkItem { LinkItem(id: "prensa-" + source.id, title: source.name, url: "https://" + site) }

    @ViewBuilder
    private var menu: some View {
        Button { onOpen() } label: { Label("Leer solo este periódico", systemImage: "newspaper") }
        Button { if let url = URL(string: "https://" + site) { NSWorkspace.shared.open(url) } } label: { Label("Abrir su web en el navegador", systemImage: "safari") }
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(source.feed, forType: .string)
        } label: { Label("Copiar la dirección", systemImage: "doc.on.doc") }
        Button { links.refreshIcon(for: asLink) } label: { Label("Actualizar icono", systemImage: "arrow.clockwise") }
        Menu {
            ForEach(groups, id: \.self) { name in
                Button { store.setGroup(source.id, name) } label: {
                    if source.group == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            if !groups.isEmpty { Divider() }
            if source.group != nil { Button("Sin grupo") { store.setGroup(source.id, nil) } }
            Button("Nuevo grupo…") { onNewGroup() }
        } label: { Label("Mover al grupo", systemImage: "folder") }
        Divider()
        Button(role: .destructive) { store.remove(source.id) } label: { Label("Quitar el periódico", systemImage: "trash") }
    }

    var body: some View {
        let _ = links.iconRevision
        let failed = store.failed.contains(source.name), quiet = store.quiet.contains(source.name)
        // No es un botón a propósito: un botón se queda el ratón y no dejaría arrastrar.
        VStack(spacing: 8) {
            LinkIcon(link: asLink, size: 56)
            Text(source.name).font(.callout.weight(.medium)).lineLimit(3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                // Aviso: de aquí no llega nada. Amarillo si se lee pero no trae noticias recientes; rojo si ni se puede leer.
                if failed || quiet {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(failed ? Theme.red : Theme.yellow)
                }
                Text(site).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover ? 0.08 : 0.04)))
        .pressGlow(12)
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .onDrag {
            onDrag()
            return NSItemProvider(object: source.id as NSString)
        }
        .onHover { hover = $0 }
        .onAppear { links.ensureIcon(for: asLink) }
        .help(failed ? "No se ha podido leer esta web en la última actualización."
              : quiet ? "No ha llegado ninguna noticia de aquí ni hoy ni ayer. Puede que publique poco, o que la dirección no sea la buena."
              : source.feed)
        .contextMenu { menu }
    }
}

/// El bloque de Inicio: las últimas noticias y un «Ver más».
struct HomeNews: View {
    @EnvironmentObject var store: NewsStore
    @EnvironmentObject var model: AppModel
    /// El mismo grupo que en la sección de Prensa.
    @AppStorage("prensaGrupo") private var groupRaw = ""
    @AppStorage("prensaPeriodico") private var sourceRaw = ""
    /// Cuántas noticias caben en la fila: cuatro, y hasta doce en pantallas muy anchas.
    @State private var slots = 4

    var body: some View {
        let groups = store.groups
        let group = groups.contains(groupRaw) ? groupRaw : ""
        let source = store.sources.contains { $0.name == sourceRaw } ? sourceRaw : ""
        let names = !source.isEmpty ? Set([source]) : (group.isEmpty ? Set<String>() : store.names(inGroup: group))
        let latest = names.isEmpty ? Array(store.items.prefix(slots)) : Array(store.items.lazy.filter { names.contains($0.source) }.prefix(slots))
        if !store.sources.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Últimas noticias").font(.headline).foregroundStyle(.secondary)
                    if store.loading { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Ver más") { model.route = .news }.buttonStyle(.borderless)
                }
                ChipFlow(spacing: 6) {
                    NewsChip(title: "Todas", selected: group.isEmpty && source.isEmpty, small: true) { groupRaw = ""; sourceRaw = "" }
                    ForEach(groups, id: \.self) { name in
                        NewsChip(title: name, selected: group == name && source.isEmpty, small: true) { groupRaw = name; sourceRaw = "" }
                    }
                    NewsSourcePicker(small: true)
                }
                if latest.isEmpty {
                    Text(store.loading ? "Buscando noticias…" : "Sin noticias por ahora.").font(.callout).foregroundStyle(.secondary)
                } else {
                    // Las últimas, en una fila. Cada tarjeta mide siempre lo mismo: si hay menos noticias que huecos, los huecos
                    // se quedan vacíos en vez de estirar las tarjetas (tres tarjetas a todo lo ancho quedaban enormes).
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(latest) { item in HomeNewsCard(item: item).frame(minWidth: 0, maxWidth: .infinity) }
                        ForEach(0..<max(0, slots - latest.count), id: \.self) { _ in Color.clear.frame(minWidth: 0, maxWidth: .infinity).frame(height: 1) }
                    }
                    .background(GeometryReader { geo in
                        Color.clear.onChange(of: geo.size.width, initial: true) { _, width in
                            // Cuanto más ancha la ventana, más noticias entran (hasta doce), con tarjetas de un tamaño parecido siempre; para el resto está «Ver más».
                            let fit = min(12, max(4, Int(width / 230)))
                            if fit != slots { slots = fit }
                        }
                    })
                }
            }
            .homeBlock()
            .onAppear { store.refreshIfStale() }
        }
    }
}

private struct HomeNewsCard: View {
    let item: NewsItem
    @EnvironmentObject var store: NewsStore
    @State private var hover = false

    var body: some View {
        Button {
            store.reading = item
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                NewsPhoto(url: item.image, article: item.image == nil ? item.link : nil, maxPixels: 560)
                    .frame(maxWidth: .infinity)
                    .frame(height: 110)
                    .clipped()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(item.source).font(.caption2.weight(.semibold)).foregroundStyle(Theme.green).lineLimit(1)
                        NewsStamp(item: item, font: .caption2)
                    }
                    Text(item.title).font(.callout.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            }
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) { if hover { NewsDots(item: item).padding(6) } }
        .onHover { hover = $0 }
        .contextMenu { NewsItemMenu(item: item) }
    }
}
