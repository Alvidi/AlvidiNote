import SwiftUI
import AppKit

/// Los favoritos mientras la app está abierta. Se guardan en las preferencias (clave «favoritos») y PrefsMirror los
/// copia a organizacion.json, dentro de la carpeta de datos. Las cuentas están en FavoriteList (Core).
final class Favorites: ObservableObject {
    static let shared = Favorites()
    @Published private(set) var ids: [String]
    private var observer: NSObjectProtocol?

    private init() {
        ids = UserDefaults.standard.stringArray(forKey: FavoriteList.key) ?? []
        // Al abrir otra carpeta de datos, PrefsMirror pone en las preferencias los favoritos que trae: se recogen aquí.
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    private func reload() {
        let now = UserDefaults.standard.stringArray(forKey: FavoriteList.key) ?? []
        if now != ids { ids = now }
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// La añade al final de los favoritos, o la quita si ya estaba. `title` es para el diario.
    func toggle(_ id: String, title: String) {
        guard !id.isEmpty else { return }
        let adding = !ids.contains(id)
        save(FavoriteList.toggled(ids, id))
        Journal.log((adding ? "Favoritos: añade " : "Favoritos: quita ") + title)
    }

    func move(_ id: String, toGap gap: Int, title: String) {
        let list = FavoriteList.moved(ids, id, toGap: gap)
        guard list != ids else { return }
        save(list)
        Journal.log("Favoritos: cambia de sitio " + title)
    }

    private func save(_ list: [String]) {
        ids = list
        UserDefaults.standard.set(list, forKey: FavoriteList.key)
    }
}

/// «Favoritos» en la barra lateral, encima de «Páginas»: las páginas marcadas con la estrella, en el orden que se les
/// dé. Solo sale si hay alguna. Se pulsan para abrirlas y se cambian de sitio arrastrándolas (sale la raya verde).
/// Vista aparte para que marcar una favorita repinte solo esto, no el árbol de páginas.
struct FavoritesSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var favorites = Favorites.shared
    @State private var dragId: String?
    /// Mientras se arrastra: el hueco donde quedaría (nil si se quedaría donde estaba).
    @State private var gap: Int?
    /// Alto de una fila (28) más el hueco entre filas (1).
    private static let pitch: CGFloat = 29
    fileprivate static let space = "favoritos"

    var body: some View {
        let pages = FavoriteList.visible(favorites.ids, pages: model.byId, hidden: { model.isHidden($0) })
        if !pages.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text("Favoritos").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
                    // Arrastrando el título hasta Inicio, su bloque vuelve a salir allí (como las demás secciones).
                    .onDrag { NSItemProvider(object: (HomeBlocks.dragPrefix + "favoritos") as NSString) }
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(pages) { page in
                        FavoriteRow(page: page, selected: model.route == .page(page.id), dimmed: dragId == page.id,
                                    open: { model.route = .page(page.id) },
                                    remove: { favorites.toggle(page.id, title: model.title(page.id)) },
                                    onDrag: { dragChanged(page.id, $0, in: pages) },
                                    onDrop: { dragEnded(page.id) })
                    }
                }
                .coordinateSpace(name: Self.space)
                .overlay(alignment: .topLeading) {
                    if let gap {
                        Capsule().fill(Theme.green).frame(height: 2.5).padding(.leading, 8)
                            .offset(y: CGFloat(gap) * Self.pitch - 1.75)
                    }
                }
            }
        }
    }

    private func dragChanged(_ id: String, _ y: CGFloat, in pages: [PageMeta]) {
        dragId = id
        guard let from = pages.firstIndex(where: { $0.id == id }) else { gap = nil; return }
        let to = max(0, min(pages.count, Int((y / Self.pitch).rounded())))
        // Justo encima o justo debajo de sí misma: no se mueve.
        let next: Int? = (to == from || to == from + 1) ? nil : to
        if gap != next { gap = next }
    }

    private func dragEnded(_ id: String) {
        if let gap {
            // El hueco cuenta solo las que se ven; en la lista guardada puede haber archivadas entre medias.
            let shown = FavoriteList.visible(favorites.ids, pages: model.byId, hidden: { model.isHidden($0) }).map(\.id)
            let target = gap < shown.count ? favorites.ids.firstIndex(of: shown[gap]) ?? favorites.ids.count : favorites.ids.count
            withAnimation(.easeOut(duration: 0.16)) { favorites.move(id, toGap: target, title: model.title(id)) }
        }
        dragId = nil
        gap = nil
    }
}

/// Una página en Favoritos: como las del árbol, pero sin subpáginas.
private struct FavoriteRow: View {
    let page: PageMeta
    let selected: Bool
    let dimmed: Bool
    let open: () -> Void
    let remove: () -> Void
    let onDrag: (CGFloat) -> Void
    let onDrop: () -> Void
    @State private var hover = false
    private var tint: Color? { PageTint.color(page.color) }

    @ViewBuilder
    private var menu: some View {
        Button("Quitar de favoritos", action: remove)
    }

    var body: some View {
        HStack(spacing: 4) {
            // El hueco de la flecha de las páginas, para que los iconos queden en línea con los de «Páginas».
            Color.clear.frame(width: 18, height: 28)
            PageIcon(meta: page).frame(width: 18)
            Text(page.displayTitle).lineLimit(1)
                .fontWeight(tint == nil ? .regular : .semibold)
                .foregroundStyle(tint ?? Color.primary)
            Spacer(minLength: 0)
            if hover, !dimmed {
                Menu { menu } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Opciones del favorito")
            }
        }
        .padding(.leading, 2).padding(.trailing, 6)
        .frame(height: 28)
        .background(alignment: .leading) {
            if let tint { RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.14)) }
        }
        .overlay(alignment: .leading) {
            if let tint { RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3).padding(.vertical, 5) }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.12) : (hover ? Color.primary.opacity(0.06) : Color.clear)))
        .opacity(dimmed ? 0.35 : 1)
        .pressGlow()
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(FavoritesSection.space))
                .onChanged { onDrag($0.location.y) }
                .onEnded { _ in onDrop() }
        )
        .onHover { hover = $0 }
        .contextMenu { menu }
    }
}

/// «Añadir a favoritos» / «Quitar de favoritos» en el menú de una página de la barra lateral. Mira los favoritos él
/// solo, para que las filas del árbol no tengan que repintarse cuando cambian.
struct FavoriteMenuItem: View {
    let id: String
    /// El nombre que se ve de la página, para el diario.
    let title: String
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        Button(favorites.contains(id) ? "Quitar de favoritos" : "Añadir a favoritos") {
            favorites.toggle(id, title: "«" + title + "» [" + id + "]")
        }
    }
}

/// La estrella de la barra de arriba de una página: la marca como favorita o la quita (como en Notion).
/// `id` vacío: aún no hay página delante (sale quieta). `title` es para el diario y solo se pide al pulsar.
struct FavoriteStar: View {
    let id: String
    let title: () -> String
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        let on = !id.isEmpty && favorites.contains(id)
        Button {
            guard !id.isEmpty else { return }
            favorites.toggle(id, title: title())
        } label: {
            Label(on ? "Quitar de favoritos" : "Añadir a favoritos", systemImage: on ? "star.fill" : "star")
                .foregroundStyle(on ? Theme.yellow : Color.secondary)
        }
        .help(on ? "Quitar de favoritos" : "Añadir a favoritos: sale arriba en la barra lateral")
        .disabled(id.isEmpty)
    }
}
