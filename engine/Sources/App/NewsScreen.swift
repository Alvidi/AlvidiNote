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
                    Label("Añadir", systemImage: "plus").font(.callout)
                        .padding(.horizontal, 10).frame(height: 28)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Añadir periódicos y ordenarlos en grupos")
            }
            Divider()
        }
    }

    var body: some View {
        let names = !source.isEmpty ? Set([source]) : (group.isEmpty ? Set<String>() : store.names(inGroup: group))
        let shown = names.isEmpty ? store.items : store.items.filter { names.contains($0.source) }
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
        .sheet(isPresented: $managing) { NewsSourcesSheet().environmentObject(store) }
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
                NewsPhoto(url: item.image, article: item.dated ? nil : item.link, maxPixels: 1240)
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
private struct NewsSourcesSheet: View {
    @EnvironmentObject var store: NewsStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var message = ""
    @State private var searching = false
    @State private var newGroup = ""
    /// Grupos recién creados que todavía no tienen ningún periódico dentro.
    @State private var empty: [String] = []
    /// La columna sobre la que se está arrastrando ("" es «Sin grupo»).
    @State private var target: String?

    private var columns: [String] { store.groups + empty.filter { !store.groups.contains($0) } }

    private func createGroup() {
        let name = newGroup.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !columns.contains(name) else { return }
        empty.append(name)
        newGroup = ""
    }

    private func drop(_ ids: [String], into group: String) -> Bool {
        var took = false
        for id in ids where store.sources.contains(where: { $0.id == id }) {
            store.setGroup(id, group.isEmpty ? nil : group)
            took = true
        }
        return took
    }

    private func column(_ group: String) -> some View {
        let list = store.sources.filter { ($0.group ?? "") == group }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if group.isEmpty {
                    Text("Sin grupo").font(.headline).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                } else {
                    NewsGroupTitle(name: group,
                                   onRename: { new in
                                       let name = new.trimmingCharacters(in: .whitespaces)
                                       guard !name.isEmpty, name != group, !columns.contains(name) else { return }
                                       if let i = empty.firstIndex(of: group) { empty[i] = name }
                                       store.renameGroup(group, to: name)
                                   },
                                   onRemove: { empty.removeAll { $0 == group }; store.renameGroup(group, to: "") })
                }
                Text("\(list.count)").font(.caption).foregroundStyle(.tertiary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if list.isEmpty {
                        Text(group.isEmpty ? "Todos están en algún grupo." : "Arrastra aquí los periódicos de este grupo.")
                            .font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6)
                    }
                    ForEach(list) { source in NewsSourceRow(source: source, groups: columns) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 230)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(target == group ? Theme.green : Color.primary.opacity(0.08), lineWidth: target == group ? 2 : 1))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, _ in drop(ids, into: group) } isTargeted: { over in
            if over { target = group } else if target == group { target = nil }
        }
    }

    /// La columna para crear un grupo: se escribe el nombre y aparece una columna nueva, lista para recibir.
    private var newColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Grupo nuevo").font(.headline).foregroundStyle(.secondary)
            TextField("Por ejemplo, Videojuegos", text: $newGroup)
                .textFieldStyle(.roundedBorder)
                .onSubmit(createGroup)
            Button("Crear grupo", action: createGroup)
                .disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 230)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tus periódicos").font(.title2.weight(.semibold))
                Text("Arrastra cada uno a su grupo. En Prensa lees por grupo.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Listo") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                TextField("Añadir un periódico: pega aquí su web, por ejemplo marca.com", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addAddress)
                if searching { ProgressView().controlSize(.small) }
                Button("Añadir", action: addAddress).disabled(searching || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red) }
            Text("Vale la dirección principal de la web: AlvidiNote busca sola dónde publica sus noticias. Si alguna no se deja, busca «RSS de» y el nombre de la web y pega esa dirección.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // El tablero: una columna por grupo, una al lado de otra. Si no caben, se desliza de lado.
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    column("")
                    ForEach(columns, id: \.self) { column($0) }
                    newColumn
                }
                .padding(.bottom, 12).padding(.horizontal, 1).padding(.top, 1)
            }
            .frame(height: 400)
        }
        .padding(20)
        .frame(width: 1000)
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

/// El nombre de un grupo, en la cabecera de su columna: con el lápiz (o doble clic) se cambia.
private struct NewsGroupTitle: View {
    let name: String
    let onRename: (String) -> Void
    let onRemove: () -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private func commit() {
        guard editing else { return }
        editing = false
        onRename(text)
    }

    var body: some View {
        if editing {
            TextField("Nombre del grupo", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { if !focused { commit() } }
                .onAppear { DispatchQueue.main.async { focused = true } }
            Button("Vale", action: commit).buttonStyle(.borderless)
        } else {
            Text(name).font(.headline).lineLimit(1)
                .onTapGesture(count: 2) { text = name; editing = true }
            Spacer(minLength: 0)
            Button { text = name; editing = true } label: { Image(systemName: "pencil").font(.caption) }
                .buttonStyle(.borderless).help("Cambiar el nombre del grupo")
            Button(action: onRemove) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                .buttonStyle(.borderless).help("Deshacer el grupo: sus periódicos quedan sin grupo")
        }
    }
}

/// Un periódico dentro de su columna: se arrastra a otra, o se cambia con el botón derecho o los tres puntos.
private struct NewsSourceRow: View {
    let source: NewsSource
    let groups: [String]
    @EnvironmentObject var store: NewsStore
    @State private var hover = false

    @ViewBuilder
    private var menu: some View {
        Button("Sin grupo") { store.setGroup(source.id, nil) }
        ForEach(groups, id: \.self) { name in Button("Mover a «\(name)»") { store.setGroup(source.id, name) } }
        Divider()
        Button("Quitar el periódico", role: .destructive) { store.remove(source.id) }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal").font(.caption2).foregroundStyle(.tertiary)
            Text(source.name).lineLimit(1)
            // Aviso: de aquí no llega nada. Amarillo si se lee pero no trae noticias recientes; rojo si ni se puede leer.
            if store.failed.contains(source.name) {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.red)
                    .help("No se ha podido leer esta web en la última actualización.")
            } else if store.quiet.contains(source.name) {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.yellow)
                    .help("No ha llegado ninguna noticia de aquí ni hoy ni ayer. Puede que publique poco, o que la dirección no sea la buena.")
            }
            Spacer(minLength: 4)
            if hover {
                Menu { menu } label: { Image(systemName: "ellipsis").frame(width: 18, height: 16) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover ? 0.1 : 0.06)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .draggable(source.id)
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
    /// Cuántas noticias caben en la fila: cuatro, y hasta seis en pantallas anchas.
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
                    // Las últimas, en una fila que ocupa todo el ancho.
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(latest) { item in HomeNewsCard(item: item).frame(minWidth: 0, maxWidth: .infinity) }
                    }
                    .background(GeometryReader { geo in
                        Color.clear.onChange(of: geo.size.width, initial: true) { _, width in
                            let fit = min(6, max(4, Int(width / 300)))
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
                NewsPhoto(url: item.image, article: item.dated ? nil : item.link, maxPixels: 560)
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
