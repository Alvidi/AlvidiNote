import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Dónde está cada fila de la barra lateral, para saber sobre cuál se suelta lo que se arrastra.
/// Dónde está cada página de la barra lateral, en coordenadas de la ventana. Sirve para soltar sobre una de ellas
/// un bloque que se arrastra desde la página abierta.
final class SidebarTargets {
    static let shared = SidebarTargets()
    /// Las filas, en el espacio de la barra lateral, y dónde empieza ese espacio en la ventana.
    var rows: [String: CGRect] = [:]
    var origin: CGPoint = .zero
    /// La zona visible de la barra lateral, en la ventana.
    var visible: CGRect = .zero

    func hit(_ point: CGPoint) -> String? {
        guard visible.contains(point) else { return nil }
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return rows.first { $0.value.contains(local) }?.key
    }

    /// La página cuya fila está a la altura del puntero, y a qué altura de ella va (0 arriba, 1 abajo). Solo mira
    /// la altura, para que el hueco entre dos filas no cuente como fuera de la lista.
    func locate(_ point: CGPoint) -> (id: String, fraction: CGFloat)? {
        guard visible.contains(point) else { return nil }
        let y = point.y - origin.y
        guard let row = rows.first(where: { y >= $0.value.minY - 0.5 && y <= $0.value.maxY + 0.5 }) else { return nil }
        return (row.key, (y - row.value.minY) / max(1, row.value.height))
    }

    /// ¿Está el puntero justo debajo de la última página (donde «Nueva página»)? Soltar ahí es sacar algo arriba
    /// del todo, fuera de cualquier página.
    func hitsRoot(_ point: CGPoint) -> Bool {
        guard visible.contains(point), let bottom = rows.values.map(\.maxY).max() else { return false }
        let y = point.y - origin.y
        return y > bottom && y < bottom + 70
    }
}

private struct RowFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Barra lateral hecha a mano (sin la lista de macOS) para que las filas se pulsen a la primera
/// y se arrastren al instante, como en Notion.
struct Sidebar: View {
    @EnvironmentObject var links: LinkStore
    @EnvironmentObject var model: AppModel
    /// Dónde está cada fila (para arrastrar). Se guarda sin repintar la barra lateral cada vez que algo se mueve.
    @State private var frameBox = FrameBox<String>()
    private var frames: [String: CGRect] { frameBox.frames }
    /// Mientras se arrastra: la página y dónde va el puntero.
    @State private var dragId: String?
    @State private var dragPoint: CGPoint = .zero
    @State private var toRootEnd = false

    private static let space = "barraLateral"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                // El buscador, arriba del todo y con forma de campo (como en Notion).
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text("Buscar")
                    Spacer(minLength: 0)
                    Text("⌘K").font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
                .pressGlow(7)
                .contentShape(Rectangle())
                .onTapGesture { model.showSearch = true }
                .help("Buscar en el cuaderno (⌘K)")
                .padding(.bottom, 8)
                NavRow(title: "Inicio", symbol: "house", selected: model.route == .home) { model.route = .home }
                NavRow(title: "Calendario", symbol: "calendar", selected: model.route == .calendar, block: "hoy") { model.route = .calendar }
                NavRow(title: "Enlaces web", symbol: "link", selected: model.route == .links, block: "enlaces") { model.route = .links }
                NavRow(title: "Enlaces locales", symbol: "folder", selected: model.route == .localLinks, block: "locales") { model.route = .localLinks }
                    // Soltar una carpeta del Finder sobre la fila la añade a Enlaces locales.
                    .onDrop(of: [UTType.fileURL], isTargeted: nil) { links.accept($0, local: true) }
                NavRow(title: "Inversiones", symbol: "chart.line.uptrend.xyaxis", selected: model.route == .invest, block: "inversiones") { model.route = .invest }
                NavRow(title: "Notas rápidas", symbol: "note.text", selected: model.route == .notes, block: "notas") { model.route = .notes }
                NavRow(title: "Prensa", symbol: "newspaper", selected: model.route == .news, block: "prensa") { model.route = .news }

                // Las páginas marcadas con la estrella, arriba (solo si hay alguna). Ver Favorites.swift.
                FavoritesSection()
                Text("Páginas").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
                ForEach(model.sidebarChildren(of: nil)) { page in
                    TreeRow(page: page, depth: 0, dragId: dragId, drag: model.drag, onDrag: dragChanged, onDrop: dragEnded)
                }
                RootEndMark(drag: model.drag, nested: dragId.map { model.byId[$0]?.parent != nil } ?? false, here: toRootEnd)
                NavRow(title: "Nueva página", symbol: "plus", selected: false, dimmed: true) { model.createPage() }

                Divider().padding(.vertical, 10).padding(.horizontal, 8)
                NavRow(title: "Archivo", symbol: "archivebox", selected: model.route == .archive) { model.route = .archive }
                NavRow(title: "Opciones", symbol: "gearshape", selected: model.route == .settings) { model.route = .settings }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(RowFrames.self) { frameBox.frames = $0; SidebarTargets.shared.rows = $0.filter { model.byId[$0.key] != nil } }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { SidebarTargets.shared.origin = geo.frame(in: .global).origin }
                    .onChange(of: geo.frame(in: .global).origin) { _, now in SidebarTargets.shared.origin = now }
            })
            .overlay(alignment: .topLeading) { ghost }
        }
        // Abajo del todo, siempre a la vista: qué programa es, su versión y de quién es.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text("AlvidiNote " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                Text("© 2026 Alvidi")
            }
            .font(.system(size: 10)).foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { SidebarTargets.shared.visible = geo.frame(in: .global) }
                .onChange(of: geo.frame(in: .global)) { _, now in SidebarTargets.shared.visible = now }
        })
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Nueva página") { model.createPage() }
                } label: { Label("Nueva", systemImage: "square.and.pencil") }
                primaryAction: { model.createPage() }
                .help("Nueva página")
            }
        }
    }

    /// La página que se arrastra, siguiendo al puntero.
    @ViewBuilder
    private var ghost: some View {
        if let id = dragId, let page = model.byId[id] {
            HStack(spacing: 6) {
                PageIcon(meta: page)
                Text(page.displayTitle).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.green.opacity(0.7)))
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            .fixedSize()
            .offset(x: dragPoint.x + 10, y: dragPoint.y - 12)
            .allowsHitTesting(false)
        }
    }

    // MARK: Arrastrar

    /// Según por dónde va el puntero, decide si la página iría encima, dentro o debajo de una fila.
    private func dragChanged(_ id: String, _ point: CGPoint) {
        if dragId == nil { model.drag.dragging = id }
        dragId = id
        dragPoint = point
        let known = model.byId
        let rows = frames.filter { known[$0.key] != nil }
        if let hit = rows.first(where: { point.y >= $0.value.minY - 0.5 && point.y <= $0.value.maxY + 0.5 }) {
            toRootEnd = false
            let t = (point.y - hit.value.minY) / max(1, hit.value.height)
            let drop = model.sidebarDrop(moving: id, over: hit.key, at: t)
            if model.drag.dropTarget != drop { model.drag.dropTarget = drop }
        } else {
            model.drag.dropTarget = nil
            // Por debajo de la última página: al final de la raíz.
            toRootEnd = point.y > (rows.values.map(\.maxY).max() ?? 0)
        }
    }

    private func dragEnded(_ id: String) {
        if model.drag.dropTarget == nil, !toRootEnd {
            // Se soltó donde no cabe: sobre sí misma, sobre una de sus subpáginas o fuera de la lista.
            let over = frames.first { dragPoint.y >= $0.value.minY && dragPoint.y <= $0.value.maxY }?.key
            var why = " (fuera de las filas)"
            if let over {
                let kind: String = over == id ? ", ella misma" : (model.isDescendant(over, of: id) ? ", una subpágina suya" : "")
                why = " (estaba sobre " + model.title(over) + kind + ")"
            }
            Journal.log("Barra lateral: arrastra " + model.title(id) + " y la suelta sin destino válido" + why)
        } else if toRootEnd, model.drag.dropTarget == nil {
            Journal.log("Barra lateral: arrastra " + model.title(id) + " al final de la raíz")
        }
        withAnimation(.easeOut(duration: 0.16)) {
            if let drop = model.drag.dropTarget {
                model.place(id, relativeTo: drop.id, zone: drop.zone)
                if drop.zone == .inside { model.setExpanded(drop.id, true) }
            } else if toRootEnd {
                model.move(id, into: nil)
            }
        }
        model.drag.dropTarget = nil
        model.drag.dragging = nil
        dragId = nil
        toRootEnd = false
    }

    // MARK: Filas

    fileprivate static func frameReader(_ id: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: RowFrames.self, value: [id: geo.frame(in: .named(space))])
        }
    }

    fileprivate static var spaceName: String { space }
}

extension SidebarDrop {
    /// Debajo de la última página: soltar ahí saca lo que se lleva arriba del todo.
    static let rootEnd = SidebarDrop(id: "", zone: .after)
}

extension AppModel {
    /// Dónde quedaría una página soltada sobre una fila de la barra lateral, según a qué altura de la fila va el
    /// puntero (0 arriba, 1 abajo): por el borde de arriba o el de abajo, encima o debajo de esa página y a su mismo
    /// nivel (así se saca de donde estaba); por el centro, dentro. Lo mismo arrastrando en la barra que desde una página.
    /// Debajo de una página desplegada va la primera de sus subpáginas, que es donde se ve la raya (como en Notion).
    /// nil si ahí no puede ir: sobre sí misma o sobre una de sus subpáginas.
    func sidebarDrop(moving id: String, over row: String, at t: CGFloat, inside: Bool = true) -> SidebarDrop? {
        guard row != id, byId[id] != nil, !isDescendant(row, of: id), let target = byId[row] else { return nil }
        let zone: DropZone
        if target.isDatabase || !inside { zone = t < 0.5 ? .before : .after }
        else {
            // Si la fila es de otro nivel que la página que se lleva, lo más probable es que se quiera
            // dejar a su lado (sacarla o cambiarla de nivel): los bordes de «encima» y «debajo» son más anchos.
            let edge: CGFloat = target.parent != byId[id]?.parent ? 0.36 : 0.3
            zone = t < edge ? .before : (t > 1 - edge ? .after : .inside)
        }
        if zone == .after, expanded.contains(row), let first = sidebarChildren(of: row).first(where: { $0.id != id }) {
            return SidebarDrop(id: first.id, zone: .before)
        }
        return SidebarDrop(id: row, zone: zone)
    }
}

/// El final de la lista de páginas mientras se arrastra: soltar ahí saca la página arriba del todo.
private struct RootEndMark: View {
    @ObservedObject var drag: SidebarDragState
    /// Se arrastra en la barra una página que está dentro de otra: se enseña el sitio donde soltarla para sacarla.
    let nested: Bool
    /// El puntero de un arrastre en la barra está ahí.
    let here: Bool

    var body: some View {
        // También cuando lo que llega es una subpágina arrastrada desde la página abierta.
        let on: Bool = here || drag.dropTarget == SidebarDrop.rootEnd
        if nested {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.to.line")
                Text("Suelta aquí para sacarla arriba del todo").lineLimit(1)
            }
            .font(.caption).foregroundStyle(on ? Color.white : Theme.green)
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.green.opacity(on ? 0.85 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.green.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .padding(.top, 3)
        } else if on {
            Capsule().fill(Theme.green).frame(height: 2.5).padding(.horizontal, 8)
        }
    }
}

/// Fila fija de la barra lateral (Inicio, Calendario…): toda la fila se puede pulsar.
private struct NavRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    var dimmed = false
    /// Una fila que destaca: icono y texto de este color.
    var tint: Color? = nil
    /// El bloque de Inicio al que corresponde: arrastrando la fila hasta Inicio, el bloque vuelve a salir allí.
    var block: String? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        if let block {
            row.onDrag { NSItemProvider(object: (HomeBlocks.dragPrefix + block) as NSString) }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(tint ?? (selected ? Theme.green : Color.secondary))
            Text(title).lineLimit(1).foregroundStyle(tint ?? (dimmed ? Color.secondary : Color.primary))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.12) : (hover ? Color.primary.opacity(0.06) : Color.clear)))
        .pressGlow()
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hover = $0 }
    }
}

/// Una página en el árbol, con sus subpáginas debajo si está desplegada.
struct TreeRow: View {
    let page: PageMeta
    let depth: Int
    let dragId: String?
    @ObservedObject var drag: SidebarDragState
    let onDrag: (String, CGPoint) -> Void
    let onDrop: (String) -> Void
    @EnvironmentObject var model: AppModel
    @State private var hover = false
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    private var tint: Color? { PageTint.color(page.color) }

    var body: some View {
        let kids = model.sidebarChildren(of: page.id)
        let open = model.expanded.contains(page.id)
        VStack(alignment: .leading, spacing: 1) {
            row(hasKids: !kids.isEmpty, open: open)
            if open {
                ForEach(kids) { TreeRow(page: $0, depth: depth + 1, dragId: dragId, drag: drag, onDrag: onDrag, onDrop: onDrop) }
            }
        }
    }

    /// Las opciones de la página: salen con el botón derecho y con los tres puntos que aparecen al pasar el ratón.
    private func finishRename(save: Bool) {
        guard renaming else { return }
        renaming = false
        if save { model.rename(page.id, to: newName.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    @ViewBuilder
    private var menu: some View {
        FavoriteMenuItem(id: page.id, title: page.displayTitle)
        Divider()
        if !page.isLocked {
            Button("Cambiar el nombre") { newName = page.title; renaming = true }
        }
        if !page.isDatabase {
            Button("Nueva subpágina") { model.createPage(parent: page.id) }
            Divider()
        }
        Menu("Color") {
            Button("Sin color") { model.setColor(page.id, nil) }
            Divider()
            ForEach(PageTint.names, id: \.0) { name, label in
                Button(label) { model.setColor(page.id, name) }
            }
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

    private var dropLine: some View {
        Capsule().fill(Theme.green).frame(height: 2.5).padding(.leading, CGFloat(depth) * 14 + 8)
    }

    private func row(hasKids: Bool, open: Bool) -> some View {
        let selected = model.route == .page(page.id)
        let target = drag.dropTarget
        return HStack(spacing: 4) {
            // Flecha para desplegar: con zona de clic amplia.
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(open ? 90 : 0))
                .foregroundStyle(.secondary)
                .opacity(hasKids ? 1 : 0)
                .frame(width: 18, height: 28)
                .contentShape(Rectangle())
                .onTapGesture { if hasKids { withAnimation(.easeOut(duration: 0.12)) { model.setExpanded(page.id, !open) } } }
            PageIcon(meta: page).frame(width: 18)
            if renaming {
                // El nombre, editable aquí mismo: Intro (o pulsar fuera) lo guarda; Esc lo deja como estaba.
                TextField("Sin título", text: $newName)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit { finishRename(save: true) }
                    .onExitCommand { finishRename(save: false) }
                    .onChange(of: nameFocused) { if !nameFocused { finishRename(save: true) } }
                    .onClickOutside { finishRename(save: true) }
                    .onAppear { DispatchQueue.main.async { nameFocused = true } }
            } else {
                Text(page.displayTitle).lineLimit(1)
                    .fontWeight(tint == nil ? .regular : .semibold)
                    .foregroundStyle(tint ?? Color.primary)
            }
            Spacer(minLength: 0)
            if hover, dragId == nil, !renaming {
                // Los tres puntos: lo mismo que el botón derecho, para quien no lo tenga a mano.
                Menu { menu } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Opciones de la página")
            }
        }
        .padding(.leading, CGFloat(depth) * 14 + 2).padding(.trailing, 6)
        .frame(height: 28)
        // El color de la página: su nombre y una franja a la izquierda, para separar proyectos de un vistazo.
        .background(alignment: .leading) {
            if let tint { RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.14)) }
        }
        .overlay(alignment: .leading) {
            if let tint { RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3).padding(.vertical, 5) }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.12) : (hover ? Color.primary.opacity(0.06) : Color.clear)))
        .overlay {
            if target == SidebarDrop(id: page.id, zone: .inside) {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.green, lineWidth: 2)
            }
        }
        .overlay(alignment: .top) {
            if target == SidebarDrop(id: page.id, zone: .before) { dropLine.offset(y: -1.5) }
        }
        .overlay(alignment: .bottom) {
            if target == SidebarDrop(id: page.id, zone: .after) { dropLine.offset(y: 1.5) }
        }
        .opacity(dragId == page.id ? 0.35 : 1)
        .background(Sidebar.frameReader(page.id))
        .pressGlow()
        .contentShape(Rectangle())
        .onTapGesture { model.route = .page(page.id) }
        // Arrastrar: empieza en cuanto el puntero se mueve unos puntos, sin esperar.
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(Sidebar.spaceName))
                .onChanged { onDrag(page.id, $0.location) }
                .onEnded { _ in onDrop(page.id) }
        )
        .onHover { hover = $0 }
        .contextMenu { menu }
    }
}
