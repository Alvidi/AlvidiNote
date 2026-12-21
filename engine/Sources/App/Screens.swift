import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Inicio

struct HomeScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var links: LinkStore
    @EnvironmentObject var market: MarketStore
    @EnvironmentObject var news: NewsStore
    @AppStorage("inicioQuitados") private var removedRaw = ""
    @State private var dropping = false
    @AppStorage("inicioOrden") private var orderRaw = ""
    @AppStorage("inicioEncogidos") private var collapsedRaw = ""
    /// Para que el bloque «Favoritos» cambie en cuanto se marca o se quita una (ver Favorites.swift).
    @ObservedObject private var favorites = Favorites.shared

    private static let all = HomeBlocks.all
    private static let titles = HomeBlocks.titles
    private var removed: Set<String> { Set(removedRaw.split(separator: ",").map(String.init)) }

    /// Quita un bloque de Inicio. Su apartado sigue en la barra lateral, y se puede volver a poner.
    private func remove(_ id: String) {
        var set = removed
        set.insert(id)
        withAnimation(.easeOut(duration: 0.18)) { removedRaw = set.sorted().joined(separator: ",") }
    }

    /// Vuelve a poner un bloque en Inicio, arriba del todo para que se vea.
    private func restore(_ id: String) {
        guard Self.all.contains(id) else { return }
        var set = removed
        set.remove(id)
        var list = order
        list.removeAll { $0 == id }
        list.insert(id, at: 0)
        withAnimation(.easeOut(duration: 0.18)) {
            removedRaw = set.sorted().joined(separator: ",")
            orderRaw = list.joined(separator: ",")
        }
    }

    private var order: [String] {
        var saved = orderRaw.split(separator: ",").map(String.init).filter { Self.all.contains($0) }
        var fresh = Self.all.filter { !saved.contains($0) }
        // Favoritos, si no tenía sitio guardado, va justo antes de «Tus páginas».
        if fresh.contains("favoritos"), let at = saved.firstIndex(of: "paginas") {
            saved.insert("favoritos", at: at)
            fresh.removeAll { $0 == "favoritos" }
        }
        // Las notas rápidas, si no tenían sitio guardado, van arriba del todo.
        return fresh.filter { $0 == "notas" } + saved + fresh.filter { $0 != "notas" }
    }

    /// Las páginas favoritas que se ven, en su orden: las mismas que en la barra lateral.
    private var favoritePages: [PageMeta] {
        FavoriteList.visible(favorites.ids, pages: model.byId, hidden: { model.isHidden($0) })
    }
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    /// Hay bloques que solo salen si tienen algo que enseñar.
    private func isAvailable(_ id: String) -> Bool {
        if removed.contains(id) { return false }
        switch id {
        case "prensa": return !news.sources.isEmpty
        case "enlaces": return !links.web.isEmpty
        case "locales": return !links.local.isEmpty
        case "inversiones": return !market.data.watch.isEmpty
        case "paginas": return !model.sidebarChildren(of: nil).isEmpty
        case "favoritos": return !favoritePages.isEmpty
        default: return true
        }
    }

    private func toggle(_ id: String) {
        var set = collapsed
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        collapsedRaw = set.sorted().joined(separator: ",")
    }

    @State private var dragId: String?
    @State private var dragOffset: CGFloat = 0
    /// Lo que ya se ha «gastado» del arrastre al cambiar de sitio con otros bloques.
    @State private var dragBase: CGFloat = 0
    @State private var heights: [String: CGFloat] = [:]
    private static let gap: CGFloat = 16

    /// Mientras se arrastra un bloque: cuando pasa de la mitad del vecino, se cambian de sitio.
    private func dragChanged(_ id: String, _ translation: CGFloat, within shown: [String]) {
        if dragId != id { dragId = id; dragBase = 0 }
        var offset = translation + dragBase
        if let at = shown.firstIndex(of: id) {
            if offset > 0, at + 1 < shown.count {
                let below = heights[shown[at + 1]] ?? 80
                if offset > below / 2 + Self.gap { swap(id, shown[at + 1]); dragBase -= below + Self.gap; offset -= below + Self.gap }
            } else if offset < 0, at > 0 {
                let above = heights[shown[at - 1]] ?? 80
                if -offset > above / 2 + Self.gap { swap(id, shown[at - 1]); dragBase += above + Self.gap; offset += above + Self.gap }
            }
        }
        dragOffset = offset
    }

    private func swap(_ a: String, _ b: String) {
        var full = order
        guard let i = full.firstIndex(of: a), let j = full.firstIndex(of: b) else { return }
        full.swapAt(i, j)
        Journal.log("Inicio: el bloque «\(a)» cambia de sitio con «\(b)»")
        withAnimation(.easeInOut(duration: 0.2)) { orderRaw = full.joined(separator: ",") }
    }

    @ViewBuilder
    private func block(_ id: String) -> some View {
        switch id {
        case "hoy": TodayEvents().homeBlock()
        case "notas": HomeStickies()
        case "prensa": HomeNews()
        case "enlaces": HomeLinks(local: false)
        case "locales": HomeLinks(local: true)
        case "inversiones": HomeMarkets()
        case "favoritos": favoritesBlock
        case "paginas":
            VStack(alignment: .leading, spacing: 10) {
                Text("Tus páginas").font(.headline).foregroundStyle(.secondary)
                FolderGrid(roots: model.sidebarChildren(of: nil))
            }
            .homeBlock()
        default: recentBlock
        }
    }

    /// «Favoritos»: las páginas de la estrella, en el orden de la barra lateral. Se pulsan para abrirlas.
    private var favoritesBlock: some View {
        let pages = favoritePages
        return VStack(alignment: .leading, spacing: 4) {
            Text("Favoritos").font(.headline).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(Array(pages.enumerated()), id: \.element.id) { index, p in
                if index > 0 { Divider() }
                Button { model.route = .page(p.id) } label: {
                    HStack(spacing: 12) {
                        PageIcon(meta: p, size: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.displayTitle)
                            let path = model.path(of: p.id).map(\.displayTitle).joined(separator: " › ")
                            if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .homeBlock()
    }

    private var recentBlock: some View {
        let recent = model.recentPages.prefix(8)
        return VStack(alignment: .leading, spacing: 4) {
            Text("Editado hace poco").font(.headline).foregroundStyle(.secondary).padding(.bottom, 4)
            if recent.isEmpty {
                Text("Crea tu primera página para empezar.").foregroundStyle(.tertiary)
            }
            ForEach(Array(recent.enumerated()), id: \.element.id) { index, p in
                if index > 0 { Divider() }
                Button { model.route = .page(p.id) } label: {
                    HStack(spacing: 12) {
                        PageIcon(meta: p, size: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.displayTitle)
                            let path = model.path(of: p.id).map(\.displayTitle).joined(separator: " › ")
                            if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                        }
                        Spacer()
                        Text(relativeDate(p.updated)).font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .homeBlock()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "house.fill").font(.system(size: 26)).foregroundStyle(Theme.green)
                    Text("Inicio").font(.system(size: 34, weight: .bold))
                }
                .padding(.top, 48)
                Text("Todo lo que escribes aquí se guarda solo en este Mac.").foregroundStyle(.secondary).padding(.top, 4)
                BackupWarning()
                // Lo que se puede crear dentro de Páginas.
                HStack {
                    Button { model.createPage() } label: { Label("Nueva página", systemImage: "doc.badge.plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.green).fixedSize()
                    // Lo demás (bases de datos, tableros, pizarras, enlaces…) se mete dentro de la página con «/».
                }
                .controlSize(.large)
                .padding(.vertical, 24)

                // Cada apartado va en su propio bloque. El orden y cuáles están encogidos los decide el usuario.
                VStack(alignment: .leading, spacing: 16) {
                    let shown = order.filter(isAvailable)
                    ForEach(shown, id: \.self) { id in
                        HomeItem(title: Self.titles[id]?.0 ?? id, symbol: Self.titles[id]?.1 ?? "square",
                                 collapsed: collapsed.contains(id), onToggle: { toggle(id) }, onRemove: { remove(id) }) {
                            block(id)
                        }
                        // Los bloques solo se miden mientras se arrastra uno. Medirlos siempre hacía que cada
                        // fotograma del deslizamiento recalculase todas las medidas de Inicio.
                        .background {
                            if dragId != nil {
                                GeometryReader { geo in
                                    Color.clear.preference(key: HomeHeights.self, value: [id: geo.size.height])
                                }
                            }
                        }
                        // Se coge el bloque por cualquier hueco libre y se arrastra arriba o abajo.
                        .offset(y: dragId == id ? dragOffset : 0)
                        .scaleEffect(dragId == id ? 1.01 : 1)
                        // La sombra solo existe mientras se arrastra: tenerla siempre (aunque invisible) frenaba el deslizamiento.
                        .shadow(color: .black.opacity(dragId == id ? 0.35 : 0), radius: dragId == id ? 14 : 0, y: dragId == id ? 6 : 0)
                        .zIndex(dragId == id ? 1 : 0)
                        .transaction { if dragId == id { $0.animation = nil } }
                        // En coordenadas de la ventana: si se midiera respecto al propio bloque, cada cambio de sitio
                        // movería la referencia y el bloque saltaría de un lado a otro.
                        .gesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                            .onChanged { value in dragChanged(id, value.translation.height, within: shown) }
                            .onEnded { _ in
                                withAnimation(.easeOut(duration: 0.18)) { dragOffset = 0 }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { dragId = nil; dragBase = 0 }
                            })
                    }
                }
                .onPreferenceChange(HomeHeights.self) { heights = $0 }
                .padding(.bottom, 40)
            }
            // Inicio ocupa todo el ancho de la ventana, como el resto de pantallas.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.green, lineWidth: 2).padding(10).allowsHitTesting(false) }
        }
        // Arrastrando un apartado desde la barra lateral hasta aquí, su bloque vuelve a Inicio.
        .onDrop(of: [UTType.text], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                    guard let text = value as? String, text.hasPrefix(HomeBlocks.dragPrefix) else { return }
                    let id = String(text.dropFirst(HomeBlocks.dragPrefix.count))
                    Task { @MainActor in restore(id) }
                }
            }
            return true
        }
        .pullToRefresh("inicio") {
            market.refresh()
            await news.refresh()
        }
        .navigationTitle("Inicio")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    let hidden = Self.all.filter { removed.contains($0) }
                    Section("Volver a poner en Inicio") {
                        if hidden.isEmpty {
                            Text("No has quitado ningún bloque")
                        } else {
                            ForEach(hidden, id: \.self) { id in
                                Button { restore(id) } label: { Label(Self.titles[id]?.0 ?? id, systemImage: Self.titles[id]?.1 ?? "square") }
                            }
                        }
                    }
                } label: {
                    Label("Más", systemImage: "ellipsis.circle")
                }
                .help("Opciones de Inicio")
            }
        }
    }
}

/// Envuelve un bloque de Inicio: al pasar el ratón salen los botones para subirlo, bajarlo o encogerlo.
/// Encogido, se queda en una tira con su nombre.
private struct HomeItem<Content: View>: View {
    let title: String
    let symbol: String
    let collapsed: Bool
    let onToggle: () -> Void
    let onRemove: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hover = false

    var body: some View {
        Group {
            if collapsed {
                // Encogido queda solo el nombre, en el mismo sitio y con la misma letra que cuando está abierto.
                Button(action: onToggle) {
                    Text(title).font(.headline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.09)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                content()
            }
        }
        // La flechita va siempre en el mismo sitio, a la izquierda del nombre: abre y cierra el bloque.
        .overlay(alignment: .topLeading) {
            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 16, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .padding(.top, 14)
            .help(collapsed ? "Mostrar \(title)" : "Encoger \(title)")
        }
        // Arriba a la derecha, solo al pasar el ratón: quitar el bloque de Inicio.
        .overlay(alignment: .topTrailing) {
            corner("xmark", "Quitar \(title) de Inicio", onRemove)
                .offset(x: 7, y: -7)
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(hover)
        }
        .onHover { hover = $0 }
    }
}

extension HomeItem {
    fileprivate func corner(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Circle().stroke(Color.primary.opacity(0.18)))
        .help(help)
    }
}

/// Los bloques que puede tener Inicio.
enum HomeBlocks {
    static let all = ["notas", "hoy", "prensa", "enlaces", "locales", "inversiones", "favoritos", "paginas", "recientes"]
    static let titles: [String: (String, String)] = [
        "notas": ("Notas rápidas", "note.text"), "hoy": ("Calendario", "calendar"), "prensa": ("Prensa", "newspaper"),
        "enlaces": ("Enlaces web", "link"), "locales": ("Enlaces locales", "folder"),
        "inversiones": ("Inversiones", "chart.line.uptrend.xyaxis"),
        "favoritos": ("Favoritos", "star"), "paginas": ("Tus páginas", "folder"), "recientes": ("Editado hace poco", "clock"),
    ]
    /// Lo que lleva un apartado de la barra lateral cuando se arrastra hacia Inicio.
    static let dragPrefix = "alvidinote-bloque:"
}

private struct HomeHeights: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// El marco de cada apartado de Inicio.
    func homeBlock() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.09)))
    }
}

private struct CardFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Las páginas de la raíz como carpetas. Se reordenan arrastrándolas.
struct FolderGrid: View {
    let roots: [PageMeta]
    @EnvironmentObject var model: AppModel
    @State private var frames: [String: CGRect] = [:]
    @State private var dragId: String?
    @State private var dragPoint: CGPoint = .zero
    @State private var target: SidebarDrop?

    var body: some View {
        AdaptiveGrid(minimum: 220, spacing: 12, masonry: true) {
            ForEach(roots) { page in
                FolderCard(page: page)
                    .opacity(dragId == page.id ? 0.35 : 1)
                    .overlay(alignment: .leading) {
                        if target == SidebarDrop(id: page.id, zone: .before) { Capsule().fill(Theme.green).frame(width: 3).offset(x: -7) }
                    }
                    .overlay(alignment: .trailing) {
                        if target == SidebarDrop(id: page.id, zone: .after) { Capsule().fill(Theme.green).frame(width: 3).offset(x: 7) }
                    }
                    // Igual aquí: las carpetas solo se miden mientras se arrastra una.
                    .background {
                        if dragId != nil {
                            GeometryReader { geo in
                                Color.clear.preference(key: CardFrames.self, value: [page.id: geo.frame(in: .named("carpetas"))])
                            }
                        }
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .named("carpetas"))
                            .onChanged { value in
                                dragId = page.id
                                dragPoint = value.location
                                if let hit = frames.first(where: { $0.value.insetBy(dx: -6, dy: -6).contains(value.location) }), hit.key != page.id {
                                    target = SidebarDrop(id: hit.key, zone: value.location.x < hit.value.midX ? .before : .after)
                                } else {
                                    target = nil
                                }
                            }
                            .onEnded { _ in
                                if let target {
                                    withAnimation(.easeOut(duration: 0.18)) { model.place(page.id, relativeTo: target.id, zone: target.zone) }
                                }
                                dragId = nil
                                target = nil
                            }
                    )
            }
        }
        .coordinateSpace(name: "carpetas")
        .onPreferenceChange(CardFrames.self) { frames = $0 }
        .overlay(alignment: .topLeading) {
            if let id = dragId, let page = model.byId[id] {
                HStack(spacing: 6) {
                    PageIcon(meta: page, size: 15)
                    Text(page.displayTitle).fontWeight(.semibold).lineLimit(1)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.green.opacity(0.7)))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                .fixedSize()
                .offset(x: dragPoint.x + 10, y: dragPoint.y - 14)
                .allowsHitTesting(false)
            }
        }
    }
}

/// Una página de la raíz vista como una carpeta: su nombre y lo que tiene dentro.
/// El menú del botón derecho de una página, igual en Inicio que en la barra lateral.
/// «Mover a…»: elegir a qué página se lleva una página o una base de datos. Con buscador, como en Notion.
struct MoveSheet: View {
    let id: String
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    private var candidates: [PageMeta] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return model.pages.filter { page in
            !page.archived && !page.isDatabase && !page.isWhiteboard && page.id != id
                && !model.isHidden(page.id) && !model.isDescendant(page.id, of: id)
                && (q.isEmpty || page.displayTitle.localizedCaseInsensitiveContains(q))
        }
        .sorted { $0.updated > $1.updated }
    }

    private func row(_ title: String, _ detail: String, icon: AnyView, current: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            icon.frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if current { Text("Ya está aquí").font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture { if !current { action(); dismiss() } }
        .opacity(current ? 0.5 : 1)
    }

    var body: some View {
        let page = model.byId[id]
        let list = Array(candidates.prefix(200))
        VStack(alignment: .leading, spacing: 10) {
            Text("Mover «\(page?.displayTitle ?? "")» a…").font(.headline)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar una página", text: $query).textFieldStyle(.plain).focused($focused)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        row("Arriba del todo", "Fuera de cualquier página", icon: AnyView(Image(systemName: "arrow.up.to.line").foregroundStyle(.secondary)),
                            current: page?.parent == nil) { model.move(id, into: nil) }
                        Divider().padding(.vertical, 4)
                    }
                    ForEach(list) { target in
                        row(target.displayTitle, model.path(of: target.id).map(\.displayTitle).joined(separator: " / "),
                            icon: AnyView(PageIcon(meta: target)), current: page?.parent == target.id) { model.move(id, into: target.id) }
                    }
                    if list.isEmpty { Text("Ninguna página con ese nombre.").foregroundStyle(.secondary).padding(8) }
                }
            }
            .frame(height: 340)
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

private struct PageMenu: ViewModifier {
    let page: PageMeta
    @EnvironmentObject var model: AppModel

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Abrir") { model.route = .page(page.id) }
            if !page.isDatabase {
                Button("Nueva subpágina") { model.createPage(parent: page.id) }
            }
            Divider()
            Button("Subir") { model.shift(page.id, by: -1) }
            Button("Bajar") { model.shift(page.id, by: 1) }
            if page.parent != nil { Button("Sacar a la raíz") { model.move(page.id, into: nil) } }
            Button("Mover a…") { model.moving = MoveRequest(id: page.id) }
            Button("Duplicar") { model.duplicate(page.id) }
            Divider()
            Button("Archivar") { model.setArchived(page.id, true) }
        }
    }
}

extension View {
    func pageMenu(_ page: PageMeta) -> some View { modifier(PageMenu(page: page)) }
}

struct FolderCard: View {
    let page: PageMeta
    @EnvironmentObject var model: AppModel
    @State private var hover = false

    var body: some View {
        let children = model.sidebarChildren(of: page.id)
        let shown = children.prefix(5)
        VStack(alignment: .leading, spacing: 0) {
            Button { model.route = .page(page.id) } label: {
                HStack(spacing: 8) {
                    PageIcon(meta: page, size: 17)
                    Text(page.displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if !children.isEmpty { Text("\(children.count)").font(.caption).foregroundStyle(.tertiary) }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pageMenu(page)
            if !children.isEmpty {
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown)) { child in
                        Button { model.route = .page(child.id) } label: {
                            HStack(spacing: 7) {
                                PageIcon(meta: child, size: 12)
                                Text(child.displayTitle).font(.callout).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pageMenu(child)
                    }
                    if children.count > shown.count {
                        Text("y \(children.count - shown.count) más").font(.caption).foregroundStyle(.tertiary)
                            .padding(.horizontal, 12).padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(hover ? 0.07 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08)))
        .onHover { hover = $0 }
    }
}

// MARK: - Archivo

struct ArchiveScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var stickies: StickyStore
    @State private var toDelete: PageMeta?
    @State private var emptyAll = false
    /// Se está haciendo la copia de seguridad que va antes de borrar.
    @State private var copying = false

    /// Borrar para siempre solo después de una copia de seguridad hecha. Si la copia no sale, no se borra nada.
    private func afterBackup(_ work: @escaping @MainActor () -> Void) {
        guard !copying else { return }
        copying = true
        Task { @MainActor in
            let ok = await BackupCenter.shared.copyBeforeDeleting()
            copying = false
            guard ok else {
                model.errorMessage = "No se ha borrado nada: antes de borrar se hace una copia de seguridad y no ha salido. " + BackupCenter.shared.message
                return
            }
            work()
        }
    }

    var body: some View {
        let items = model.pages.filter { $0.archived && !model.isHidden($0.parent ?? "") }.sorted { $0.updated > $1.updated }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Archivo").font(.system(size: 34, weight: .bold))
                    Spacer()
                    if !items.isEmpty || !stickies.archived.isEmpty {
                        Button("Vaciar archivo…", role: .destructive) { emptyAll = true }
                    }
                }
                .padding(.top, 48)
                Text("Aquí va lo que eliminas. Puedes devolverlo a su sitio o borrarlo para siempre.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, copying ? 8 : 24)
                if copying {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Haciendo una copia de seguridad antes de borrar…").foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 16)
                }
                if items.isEmpty && stickies.archived.isEmpty { Text("El archivo está vacío.").foregroundStyle(.tertiary) }
                ForEach(items) { p in
                    HStack(spacing: 12) {
                        PageIcon(meta: p, size: 16)
                        Button(p.displayTitle) { model.route = .page(p.id) }.buttonStyle(.plain)
                        Spacer()
                        Text(relativeDate(p.updated)).font(.caption).foregroundStyle(.tertiary)
                        Button("Restaurar") { model.setArchived(p.id, false) }
                        Button { toDelete = p } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                            .help("Eliminar para siempre")
                    }
                    .padding(.vertical, 8)
                    Divider()
                }
                if !stickies.archived.isEmpty {
                    Text("Notas rápidas").font(.headline).foregroundStyle(.secondary).padding(.top, 28).padding(.bottom, 8)
                    ForEach(stickies.archived) { old in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 3).fill(StickyStore.color(old.note.color)).frame(width: 16, height: 16)
                            Text(old.note.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " · "))
                                .lineLimit(1)
                            Spacer()
                            Text(relativeDate(old.date)).font(.caption).foregroundStyle(.tertiary)
                            Button("Restaurar") { stickies.restore(old.id) }
                            Button { afterBackup { stickies.purge(old.id) } } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.red)
                                .help("Eliminar para siempre")
                        }
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
        }
        .navigationTitle("Archivo")
        .confirmationDialog("¿Eliminar «\(toDelete?.displayTitle ?? "")» para siempre?",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("Eliminar para siempre", role: .destructive) {
                if let p = toDelete { let id = p.id; afterBackup { model.deleteForever(id) } }
                toDelete = nil
            }
        } message: {
            Text("Se borrará con todo lo que tenga dentro y su historial. Antes se hace una copia de seguridad de todo.")
        }
        .confirmationDialog("¿Vaciar el archivo?", isPresented: $emptyAll, titleVisibility: .visible) {
            Button("Eliminar todo para siempre", role: .destructive) {
                // Lo que había en el momento de decir que sí; se borra después de la copia.
                let doomed = items.map(\.id)
                afterBackup {
                    for id in doomed { model.deleteForever(id) }
                    stickies.purgeAll()
                }
            }
        } message: {
            Text("Se borrarán para siempre \(items.count + stickies.archived.count) elementos con lo que tengan dentro. Antes se hace una copia de seguridad de todo.")
        }
    }
}

// MARK: - Búsqueda (⌘K)

/// Algo encontrado al buscar: una página, una nota rápida, un enlace, un evento o una noticia.
private enum Found: Identifiable {
    case page(Store.Hit), note(StickyNote), link(LinkItem), event(CalEvent), news(NewsItem)

    var id: String {
        switch self {
        case .page(let h): return "p" + h.meta.id
        case .note(let n): return "n" + n.id
        case .link(let l): return "l" + l.id
        case .event(let e): return "e" + e.id
        case .news(let n): return "w" + n.id
        }
    }
}

struct SearchSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var stickies: StickyStore
    @EnvironmentObject var links: LinkStore
    @EnvironmentObject var calendar: CalendarStore
    @EnvironmentObject var news: NewsStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [Store.Hit] = []
    @State private var others: [Found] = []
    @State private var events: [CalEvent] = []
    @State private var selected = 0

    private static let eventDay: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "d MMM yyyy"; return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Busca en todo: páginas, notas, enlaces, eventos y noticias", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onChange(of: query) { run() }
                    .onSubmit { open(selected) }
                    .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, results.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                    .onKeyPress(.escape) { dismiss(); return .handled }
                // Cerrar: con este botón o con la tecla Esc.
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Cerrar (Esc)")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if query.isEmpty { Text("Recientes").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 8) }
                    let list = results
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, found in
                        Button { open(i) } label: {
                            row(found)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8).fill(i == selected ? Theme.green.opacity(0.12) : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty && list.isEmpty {
                        Text("Nada coincide con «\(query)».").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 640, height: 460)
        .onExitCommand { dismiss() }
        // El calendario se consulta cuando se deja de teclear un momento, para no preguntarle a cada letra.
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { events = []; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            events = calendar.search(q)
        }
    }

    @ViewBuilder
    private func row(_ found: Found) -> some View {
        switch found {
        case .page(let h):
            HStack(alignment: .top, spacing: 10) {
                PageIcon(meta: h.meta, size: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.meta.displayTitle + (h.meta.archived ? "  · archivada" : "")).fontWeight(.medium)
                    let path = model.path(of: h.meta.id).map(\.displayTitle).joined(separator: " › ")
                    if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                    if !h.snippet.isEmpty { Text(h.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
            }
        case .note(let n):
            line("note.text", n.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " · "), "Nota rápida")
        case .link(let l):
            line(l.isLocal ? "folder" : "link", l.title, l.isLocal ? "Enlace local · " + l.whereText : "Enlace web · " + LinkStore.shortHost(l.url))
        case .event(let e):
            line("calendar", e.title.isEmpty ? "Sin título" : e.title,
                 (e.page != nil ? "Fecha de una página · " : "Evento · ") + Self.eventDay.string(from: e.start))
        case .news(let n):
            line("newspaper", n.title, "Prensa · " + n.source)
        }
    }

    private func line(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium).lineLimit(2).multilineTextAlignment(.leading)
                Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
        }
    }

    private var results: [Found] {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            return model.recentPages.prefix(8).map { .page(Store.Hit(meta: $0, snippet: "")) }
        }
        let pages: [Found] = hits.map { .page($0) }
        let dates: [Found] = events.map { .event($0) }
        return pages + dates + others
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

    private func run() {
        selected = 0
        hits = model.store?.search(query, limit: 30) ?? []
        let q = Self.fold(query.trimmingCharacters(in: .whitespaces))
        guard q.count >= 2 else { others = []; return }
        let notes: [Found] = stickies.notes.filter { Self.fold($0.text).contains(q) }.prefix(6).map { .note($0) }
        let found: [Found] = links.links.filter { Self.fold($0.title + " " + $0.url).contains(q) }.prefix(6).map { .link($0) }
        let press: [Found] = news.items.filter { Self.fold($0.title + " " + $0.summary).contains(q) }.prefix(6).map { .news($0) }
        others = notes + found + press
    }

    private func open(_ i: Int) {
        let list = results
        guard list.indices.contains(i) else { return }
        switch list[i] {
        case .page(let h): model.route = .page(h.meta.id)
        case .note: model.route = .notes
        case .link(let l): links.open(l)
        case .event(let e):
            if !calendar.openLinked(e) {
                calendar.jump = e.start
                model.route = .calendar
            }
        case .news(let n):
            model.route = .news
            // Al cambiar de sección el lector se cierra: la noticia se abre justo después.
            let store = news
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { store.reading = n }
        }
        dismiss()
    }
}

// MARK: - Historial

struct HistorySheet: View {
    let pageId: String
    let onRestored: () -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?

    var body: some View {
        let versions = model.store?.history(pageId) ?? []
        VStack(spacing: 0) {
            HStack {
                Text("Historial").font(.headline)
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if versions.isEmpty {
                Text("Todavía no hay versiones anteriores. Se guarda una copia cuando editas, como mucho una cada 5 minutos.")
                    .foregroundStyle(.secondary).padding(30).frame(maxHeight: .infinity)
            } else {
                HSplitView {
                    List(versions, selection: $selected) { v in
                        Text(v.date.formatted(date: .abbreviated, time: .shortened)).tag(v.id)
                    }
                    .frame(minWidth: 180, maxWidth: 220)
                    VStack(alignment: .leading) {
                        if let sel = selected, let page = try? model.store?.version(pageId, sel) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text((page.meta.emoji.map { $0 + " " } ?? "") + page.meta.displayTitle).font(.title2.bold())
                                    Text(page.content.isEmpty ? "(vacía)" : page.content).textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                            }
                            HStack {
                                Spacer()
                                Button("Restaurar esta versión") {
                                    _ = try? model.store?.restore(pageId, version: sel)
                                    onRestored()
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent).tint(Theme.green)
                            }
                            .padding()
                        } else {
                            Text("Elige una versión para verla.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
        .frame(width: 720, height: 480)
    }
}

// MARK: - Bienvenida (primera vez)

struct WelcomeScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var dataDir = AppSettings.defaultDataDir
    @State private var oldFolder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            Text("¿Dónde guardamos tus datos?").font(.system(size: 28, weight: .bold))
            Text("Ahí irán tus páginas, bases de datos, historial, archivo e imágenes. Por defecto, en la carpeta «data» junto al programa, para que todo quede en su sitio. Nada sale de este Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Image(systemName: "folder.fill").foregroundStyle(Theme.green)
                Text(dataDir.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Elegir otra…") { if let u = pickFolder(prompt: "Guardar aquí") { dataDir = AppSettings.dataFolder(for: u) } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            if Store.isDataFolder(dataDir) {
                Text("Esa carpeta ya tiene datos de AlvidiNote: se usarán tal cual.").font(.callout).foregroundStyle(Theme.green)
            }
            Text("Puedes cambiarla después en Ajustes. Si borras solo el icono de la app, tus datos se quedan.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()
            HStack {
                Toggle(isOn: Binding(get: { oldFolder != nil }, set: { on in
                    if on {
                        if let u = pickFolder(prompt: "Importar"), OldAlviNoteImporter.looksLikeOldFolder(u) { oldFolder = u }
                    } else { oldFolder = nil }
                })) {
                    Text("Importar mis notas del AlviNote antiguo")
                }
                if let oldFolder { Text(oldFolder.lastPathComponent).foregroundStyle(.secondary) }
            }

            HStack {
                Spacer()
                Button("Empezar") { start() }
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(40)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func start() {
        model.open(dataDir)
        if let oldFolder, let store = model.store, store.list().isEmpty {
            model.perform { _ = try OldAlviNoteImporter.run(from: oldFolder, into: store) }
        }
    }
}

func pickFolder(prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}
