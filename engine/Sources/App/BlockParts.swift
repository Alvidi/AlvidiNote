import SwiftUI
import AppKit

// MARK: - Asa ⋮⋮ de los bloques (tablas y bases de datos)

struct BlockChrome<Content: View>: View {
    /// Añade una línea vacía debajo del bloque (el «+», como en las líneas de texto).
    var onAdd: (() -> Void)? = nil
    let deleteTitle: String
    let onUp: () -> Void
    let onDown: () -> Void
    let onDelete: () -> Void
    /// Con qué nombre se arrastra este bloque (su identificador).
    var dragId: String? = nil
    /// «Poner al lado del bloque de arriba».
    var onBeside: (() -> Void)? = nil
    /// Dentro de una fila: «Sacar de la fila» (y entonces no hay subir/bajar).
    var onLeaveRow: (() -> Void)? = nil
    var leaveTitle = "Sacar de la fila"
    /// «Meter en un cubo».
    var onWrap: (() -> Void)? = nil
    /// Sin «+» ni asa (dentro de un cubo): el menú sale con el botón derecho.
    var bare = false
    /// Además de quitar el bloque de la página, eliminar lo que enlaza (una subpágina): va al Archivo.
    var onArchive: (() -> Void)? = nil
    /// Una línea suelta (una subpágina): además del asa, lleva los tres puntos y el botón derecho.
    var dots = false
    /// Cuánto bajan el «+» y la flecha verde, para quedar a la altura de la primera línea de lo que acompañan
    /// (una tabla deja un margen arriba para las asas de sus columnas).
    var handleDrop: CGFloat = 0
    /// «Color»: pinta el fondo del bloque (nil: sin color).
    var onColor: ((String?) -> Void)? = nil
    /// «Mover a…»: llevar lo que enlaza (una subpágina, una base de datos) a otra página.
    var onMove: (() -> Void)? = nil
    /// «Duplicar» lo que enlaza.
    var onDuplicate: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content
    @State private var hover = false
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockPickTap) private var pickTap

    private func showMenu() {
        var items: [PopMenu.Item?] = []
        if let onLeaveRow {
            items.append(.init(title: leaveTitle, symbol: "rectangle.split.2x1.slash", action: onLeaveRow))
        } else {
            items.append(.init(title: "Subir", symbol: "arrow.up", action: onUp))
            items.append(.init(title: "Bajar", symbol: "arrow.down", action: onDown))
            if let onBeside { items.append(.init(title: "Poner al lado del bloque de arriba", symbol: "rectangle.split.2x1", action: onBeside)) }
        }
        if let onWrap { items.append(.init(title: "Meter en un cubo", symbol: "shippingbox", action: onWrap)) }
        if let onMove { items.append(.init(title: "Mover a…", symbol: "arrow.turn.up.right", action: onMove)) }
        if let onDuplicate { items.append(.init(title: "Duplicar", symbol: "plus.square.on.square", action: onDuplicate)) }
        if let onColor {
            let colors = [PopMenu.Item(title: "Sin color", symbol: "circle.slash", action: { onColor(nil) })]
                + PageTint.names.map { name, label in PopMenu.Item(title: label, symbol: "circle.fill", action: { onColor(name) }) }
            items.append(.init(title: "Color", symbol: "paintpalette", action: {}, children: colors))
        }
        items.append(nil)
        // Una subpágina se archiva (nada de «quitar el enlace»); lo demás se quita de la página.
        if let onArchive { items.append(.init(title: "Archivar la página", symbol: "archivebox", action: onArchive)) }
        else { items.append(.init(title: deleteTitle, symbol: "trash", action: onDelete)) }
        PopMenu.show(items)
    }

    @ViewBuilder
    private var menuItems: some View {
        if let onLeaveRow {
            Button(leaveTitle) { onLeaveRow() }
        } else if !bare {
            Button("Subir") { onUp() }
            Button("Bajar") { onDown() }
            if let onBeside { Button("Poner al lado del bloque de arriba") { onBeside() } }
        }
        if let onWrap { Button("Meter en un cubo") { onWrap() } }
        if let onMove { Button("Mover a…") { onMove() } }
        if let onDuplicate { Button("Duplicar") { onDuplicate() } }
        if let onColor {
            Menu("Color") {
                Button("Sin color") { onColor(nil) }
                Divider()
                ForEach(PageTint.names, id: \.0) { name, label in Button(label) { onColor(name) } }
            }
        }
        Divider()
        if let onArchive { Button("Archivar la página") { onArchive() } }
        else { Button(deleteTitle, role: .destructive) { onDelete() } }
    }

    var body: some View {
        if bare {
            content()
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.05 : 0)).padding(-3))
                // Los tres puntos: el mismo menú que el botón derecho, para quien no lo tenga a mano.
                .overlay(alignment: .topTrailing) {
                    if hover {
                        Button { showMenu() } label: {
                            Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 22, height: 18)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .help("Opciones")
                    }
                }
                .onHover { hover = $0 }
                .contextMenu { menuItems }
        } else {
            full
        }
    }

    private var full: some View {
        HStack(alignment: .top, spacing: 4) {
            Button { onAdd?() } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .frame(width: 12, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover && onAdd != nil ? 1 : 0)
            .allowsHitTesting(onAdd != nil)
            .help("Añadir una línea debajo")
            .padding(.top, handleDrop)
            // El asa: se arrastra para mover el bloque; pulsada sin mover, enseña su menú.
            BlockArrow().fill(Theme.green.opacity(0.85)).frame(width: 9, height: 12)
                .frame(width: 20, height: 24)
                .contentShape(Rectangle())
                .opacity(hover ? 1 : 0)
                .help("Arrastra para mover el bloque. Pulsa para ver su menú")
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(PageBlocks.space))
                    .onChanged { if let dragId { drag?.changed(dragId, $0) } }
                    .onEnded { _ in if let dragId { drag?.ended(dragId) } })
                // Con ⇧ o ⌘ (o si ya está elegido junto a otros) el clic es para elegir varios bloques a la vez.
                .onTapGesture { if let dragId, let pickTap, pickTap(dragId) { return }; showMenu() }
                .padding(.top, handleDrop)
            content()
                .overlay(alignment: .trailing) {
                    if dots, hover {
                        Button { showMenu() } label: {
                            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 26, height: 22)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 4)
                        .help("Opciones")
                    }
                }
                .contextMenu { if dots { menuItems } }
        }
        .onHover { hover = $0 }
    }
}

/// Un desplegable (título que esconde su texto) o un destacado (aviso con icono y color de fondo).
struct NoteBlock: View {
    let kind: String
    let head: String
    let text: String
    let open: Bool
    let editable: Bool
    /// Cabecera, texto y si está abierto.
    let onChange: (String, String, Bool) -> Void
    @EnvironmentObject var model: AppModel

    static let icons = ["💡", "⚠️", "❗", "✅", "📌", "ℹ️", "🎲", "⚔️", "📖", "⭐️"]

    private var icon: String {
        let first = head.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first.isEmpty ? "💡" : first
    }
    private var color: String {
        let parts = head.split(separator: "|")
        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "gray"
        return SimpleTable.colors.contains(name) ? name : "gray"
    }

    private var editor: some View {
        MarkdownEditor(
            text: Binding(get: { text }, set: { onChange(head, $0, open) }),
            reloadToken: 0,
            resolveImage: { [weak store = model.store] path in store?.resolve(markdownPath: path) },
            saveImage: { [weak store = model.store] data, name in try? store?.saveAttachment(data: data, name: name) },
            editable: editable
        )
        .padding(.leading, -MarkdownTextView.gutter + 4)
    }

    var body: some View {
        if kind == "destacado" {
            HStack(alignment: .top, spacing: 6) {
                Menu {
                    ForEach(Self.icons, id: \.self) { one in Button(one) { onChange("\(one) | \(color)", text, true) } }
                    Divider()
                    Menu("Color") {
                        ForEach(PageTint.names, id: \.0) { name, label in Button(label) { onChange("\(icon) | \(name)", text, true) } }
                    }
                } label: { Text(icon).font(.system(size: 18)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(!editable)
                .help("Cambiar el icono o el color")
                .padding(.top, 3)
                editor
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(SimpleTable.tint(color).opacity(0.16)))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Button { onChange(head, text, !open) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 22, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Cerrar" : "Abrir")
                    CommitField(initial: head, placeholder: "Desplegable: escribe aquí el título", bold: true) { onChange($0, text, open) }
                        .font(.system(size: MarkdownTextView.bodySize))
                        .disabled(!editable)
                }
                if open { editor.padding(.leading, 26) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// La flechita de los bloques: la misma que señala cada línea de texto.
struct BlockArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + 1, y: rect.minY + 1))
        p.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
        p.closeSubpath()
        return p.strokedPath(StrokeStyle(lineWidth: 2, lineJoin: .round)).union(p)
    }
}

// MARK: - Enlace a una subpágina (como en Notion)

struct PageLinkRow: View {
    /// El id de la página y, opcionalmente, un color de fondo: "abc123 purple".
    let reference: String
    @EnvironmentObject var model: AppModel
    @State private var hover = false
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockDragId) private var dragId

    init(pageId: String) { reference = pageId }

    private var pageId: String { String(reference.split(separator: " ").first ?? "") }

    /// Color de fondo, con los mismos nombres que usa Notion.
    private var tint: Color? {
        guard let name = reference.split(separator: " ").dropFirst().first else { return nil }
        switch name {
        case "gray": return .gray
        case "brown": return .brown
        case "orange": return .orange
        case "yellow": return .yellow
        case "green", "teal": return .green   // Notion llama «teal» a su verde
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "red": return .red
        default: return nil
        }
    }

    var body: some View {
        let meta = model.byId[pageId]
        // No es un botón: así un clic abre la página y arrastrar la mueve, sin que una cosa dispare la otra.
        Group {
            HStack(spacing: 8) {
                if let meta {
                    PageIcon(meta: meta, size: 15)
                    Text(meta.displayTitle)
                        .underline(true, color: Color.primary.opacity(0.25))
                    if meta.archived { Text("archivada").font(.caption).foregroundStyle(.secondary) }
                } else {
                    Image(systemName: "doc.questionmark").foregroundStyle(.secondary)
                    Text("Esta página ya no existe").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: MarkdownTextView.bodySize, weight: .medium))
            .padding(.vertical, 4).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(tint.map { $0.opacity(hover ? 0.3 : 0.2) } ?? Color.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .onTapGesture { if meta != nil { model.route = .page(pageId) } }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(PageBlocks.space))
            .onChanged { if let dragId { drag?.changed(dragId, $0) } }
            .onEnded { _ in if let dragId { drag?.ended(dragId) } })
        .onHover { hover = $0 }
        .padding(.leading, -6)
    }
}

// MARK: - Base de datos insertada en una página

struct InlineDatabase: View {
    let dbId: String
    let onRemove: () -> Void
    /// Dentro de un bloque que ya dice lo que es (las tareas de un proyecto): sin título propio ni botón de ampliar.
    var showTitle = true
    var showExpand = false
    /// Si se da, el menú ofrece eliminar la base de datos (al Archivo) en vez de quitarla de la página.
    var onArchive: (() -> Void)? = nil
    @EnvironmentObject var model: AppModel
    @StateObject private var doc = PageDoc()
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if doc.missing {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Text("Esta base de datos ya no existe.").foregroundStyle(.secondary)
                    Button("Quitar") { onRemove() }.buttonStyle(.borderless)
                }
            } else if let page = doc.page {
                if showTitle {
                HStack(spacing: 6) {
                    PageIcon(meta: page.meta, size: 16)
                    CommitField(initial: page.meta.title, placeholder: "Base de datos sin título", bold: true) { t in
                        doc.update { $0.meta.title = t }
                        model.refresh()
                    }
                    .font(.title3)
                    .frame(maxWidth: 360, alignment: .leading)
                    if showExpand {
                        Button { model.route = .page(dbId) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Abrir a pantalla completa")
                    }
                    Spacer()
                }
                }
                DatabaseView(doc: doc, compact: true)
            }
        }
        .contextMenu {
            Button("Abrir a pantalla completa") { model.route = .page(dbId) }
            if let onArchive { Button("Archivar") { onArchive() } }
            else { Button("Quitar de la página") { confirmRemove = true } }
        }
        .confirmationDialog("¿Quitar la base de datos de esta página?", isPresented: $confirmRemove) {
            Button("Quitar de la página") { onRemove() }
        } message: {
            Text("No se borra: sigue como subpágina y puedes abrirla cuando quieras.")
        }
        .onAppear { if let s = model.store { doc.load(s, dbId) } }
        .onReceive(model.diskChanged) { doc.reloadFromDisk() }
    }
}
