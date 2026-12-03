import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.route) {
            Label("Inicio", systemImage: "house").tag(Route.home)
            Label("Calendario", systemImage: "calendar").tag(Route.calendar)
            Label("Enlaces", systemImage: "link").tag(Route.links)
            Button { model.showSearch = true } label: { Label("Buscar", systemImage: "magnifyingglass") }
                .buttonStyle(.plain)

            Section("Páginas") {
                ForEach(model.sidebarChildren(of: nil)) { page in
                    TreeRow(page: page)
                }
                // Soltar una página aquí la saca a la raíz, al final. (Un destino para toda la sección
                // tapaba el de cada fila y no dejaba reordenar las páginas de la raíz.)
                Button { model.createPage() } label: {
                    Label("Nueva página", systemImage: "plus").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dropDestination(for: String.self) { ids, _ in
                    for id in ids { model.move(id, into: nil) }
                    model.dragging = nil; model.dropTarget = nil
                    return true
                }
            }

            Section {
                Divider()
                Label("Archivo", systemImage: "archivebox").tag(Route.archive)
                Label("Opciones", systemImage: "gearshape").tag(Route.settings)
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Nueva página") { model.createPage() }
                    Button("Nueva base de datos") { model.createPage(database: true) }
                    Button("Nueva contabilidad") { model.createPage(budget: true) }
                } label: { Label("Nueva", systemImage: "square.and.pencil") }
                primaryAction: { model.createPage() }
                .help("Nueva página")
            }
        }
    }
}

struct TreeRow: View {
    let page: PageMeta
    @EnvironmentObject var model: AppModel

    var body: some View {
        let kids = model.sidebarChildren(of: page.id)
        if kids.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: Binding(get: { model.expanded.contains(page.id) }, set: { model.setExpanded(page.id, $0) })) {
                ForEach(kids) { TreeRow(page: $0) }
            } label: { row }
        }
    }

    private var dropLine: some View {
        Capsule().fill(Theme.green).frame(height: 2.5).padding(.leading, 18)
    }

    private var row: some View {
        Label {
            Text(page.displayTitle).lineLimit(1)
        } icon: {
            PageIcon(meta: page)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Con arrastrar activado, la lista de macOS a veces necesita dos clics para seleccionar: así basta uno.
        .onTapGesture { model.route = .page(page.id) }
        .tag(Route.page(page.id))
        .background {
            if model.dropTarget == SidebarDrop(id: page.id, zone: .inside) {
                RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.green, lineWidth: 2).padding(-3)
            }
        }
        .overlay(alignment: .top) {
            if model.dropTarget == SidebarDrop(id: page.id, zone: .before) { dropLine.offset(y: -4) }
        }
        .overlay(alignment: .bottom) {
            if model.dropTarget == SidebarDrop(id: page.id, zone: .after) { dropLine.offset(y: 4) }
        }
        .onDrag {
            model.dragging = page.id
            return NSItemProvider(object: page.id as NSString)
        }
        .onDrop(of: [.plainText, .text], delegate: RowDropDelegate(page: page, model: model))
        .contextMenu {
            if !page.isDatabase {
                Button("Nueva subpágina") { model.createPage(parent: page.id) }
                Button("Nueva base de datos dentro") { model.createPage(parent: page.id, database: true) }
                Button("Nueva contabilidad dentro") { model.createPage(parent: page.id, budget: true) }
                Divider()
            }
            Button("Subir") { model.shift(page.id, by: -1) }
            Button("Bajar") { model.shift(page.id, by: 1) }
            if page.parent != nil { Button("Sacar a la raíz") { model.move(page.id, into: nil) } }
            Divider()
            Button("Eliminar (va al Archivo)") { model.setArchived(page.id, true) }
        }
    }
}
