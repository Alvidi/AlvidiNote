import SwiftUI

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.route) {
            Label("Inicio", systemImage: "house").tag(Route.home)
            Button { model.showSearch = true } label: { Label("Buscar", systemImage: "magnifyingglass") }
                .buttonStyle(.plain)

            Section("Páginas") {
                ForEach(model.sidebarChildren(of: nil)) { page in
                    TreeRow(page: page)
                }
                Button { model.createPage() } label: { Label("Nueva página", systemImage: "plus").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
            .dropDestination(for: String.self) { ids, _ in
                for id in ids { model.move(id, into: nil) }
                return true
            }

            Section {
                Label("Archivo", systemImage: "archivebox").tag(Route.archive)
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Nueva página") { model.createPage() }
                    Button("Nueva base de datos") { model.createPage(database: true) }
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

    private var row: some View {
        Label {
            Text(page.displayTitle).lineLimit(1)
        } icon: {
            PageIcon(meta: page)
        }
        .tag(Route.page(page.id))
        .draggable(page.id)
        .dropDestination(for: String.self) { ids, _ in
            guard !page.isDatabase else { return false }
            for id in ids where id != page.id { model.move(id, into: page.id) }
            return true
        }
        .contextMenu {
            if !page.isDatabase {
                Button("Nueva subpágina") { model.createPage(parent: page.id) }
                Button("Nueva base de datos dentro") { model.createPage(parent: page.id, database: true) }
                Divider()
            }
            Button("Subir") { model.shift(page.id, by: -1) }
            Button("Bajar") { model.shift(page.id, by: 1) }
            if page.parent != nil { Button("Sacar a la raíz") { model.move(page.id, into: nil) } }
            Divider()
            Button("Archivar") { model.setArchived(page.id, true) }
        }
    }
}
