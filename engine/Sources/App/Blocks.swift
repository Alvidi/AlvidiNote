import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Vista de la página por bloques

struct PageBlocks: View {
    @ObservedObject var doc: PageDoc
    /// Página bloqueada: se lee y se navega, pero no se edita.
    var locked = false
    @EnvironmentObject var model: AppModel
    /// Los bloques de la página. Viven en una caja aparte: escribir dentro de un texto cambia la caja sin repintar
    /// la página entera (el editor ya enseña lo escrito); cualquier otro cambio de bloques sí repinta.
    @StateObject private var box = SegmentList()
    private var segments: [Segment] {
        get { box.list }
        nonmutating set {
            // Lo escrito y aún sin pasar al texto de la página se pasa antes del cambio: así deshacer guarda lo de antes.
            doc.settle()
            box.objectWillChange.send()
            box.list = newValue
        }
    }
    @State private var loadedToken = -1
    /// Al abrir una página larga se montan primero los bloques de arriba, que son los que se ven, y el resto en la
    /// vuelta siguiente del programa: la página sale antes y lo de abajo llega un instante después, sin notarse.
    @State private var shown = PageBlocks.firstBatch
    static let firstBatch = 8
    /// Varios bloques (líneas y bloques) elegidos a la vez, como en Notion.
    @StateObject private var pick = BlockPick()
    /// Ancho de la columna de texto. Los bloques empiezan un margen antes (sitio del «+» y la flecha)
    /// y las tablas pueden seguir a la derecha hasta el borde de la ventana.
    @Environment(\.pageColumn) private var column

    // MARK: Bloques, filas y cubos

    static let space = "bloques"
    private enum Zone { case left, right, above, below, inside }
    private enum Place { case top, row, box }
    /// Dónde está cada bloque (para arrastrar y soltar). Se guarda sin repintar: solo se consulta al arrastrar, y
    /// como @State hacía montar la página otra vez cada vez que algo cambiaba de sitio (al abrirla, al escribir).
    @State private var frameBox = FrameBox<UUID>()
    private var frames: [UUID: CGRect] { frameBox.frames }
    /// Lo que se arrastra está sobre un texto: caería entre dos de sus líneas (en qué texto y en qué punto).
    @State private var textDrop: (key: UUID, location: Int)?
    @State private var dragId: UUID?
    @State private var target: UUID?
    @State private var zone: Zone = .below
    /// La página de la barra lateral sobre la que está lo que se arrastra (para llevarlo a ella).
    @State private var sideTarget: String?
    /// Una subpágina que se lleva sobre el borde de una fila de la barra lateral: quedaría encima o debajo de esa página.
    @State private var sideSpot: SidebarDrop?

    private func addAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top ? { addLine(after: id) } : nil }
    private func besideAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top && !locked ? { beside(id) } : nil }
    private func leaveAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .top ? nil : { leave(id) } }
    private func wrapAction(_ id: UUID, _ place: Place) -> (() -> Void)? { place == .box || locked ? nil : { wrap(id) } }
    private func leaveTitle(_ place: Place) -> String { place == .box ? "Sacar del cubo" : "Sacar de la fila" }

    /// Un bloque suelto (todo lo que no es texto ni cubo) con su «+», su flecha y su menú. Vale suelto, en una fila o en un cubo.
    @ViewBuilder
    private func leaf(_ seg: Segment, _ place: Place) -> some View {
        switch seg {
        case .table(let id, let rows):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Eliminar tabla", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box, handleDrop: 26) {
                SimpleTable(rows: rows, onChange: { update(id, .table(id: id, $0)) }, onRemove: { remove(id) })
                    .environment(\.blockDragId, id.uuidString)
            }
        case .database(let id, let dbId):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Archivar la base de datos", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id); model.setArchived(dbId, true) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box,
                        onMove: locked ? nil : { doc.flush(); model.moving = MoveRequest(id: dbId) },
                        onDuplicate: locked ? nil : { doc.flush(); model.duplicate(dbId) }) {
                InlineDatabase(dbId: dbId, onRemove: { remove(id) })
            }
        case .code(let id, let lang, let text):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Eliminar bloque de código", onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box) {
                CodeBlock(lang: lang, text: text, editable: !locked) { newLang, newText in
                    update(id, .code(id: id, lang: newLang, text: newText))
                }
            }
        case .pageLink(let id, let pageId):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Quitar el enlace (la página no se borra)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box,
                        onArchive: locked ? nil : {
                            remove(id)
                            model.setArchived(String(pageId.split(separator: " ").first ?? ""), true)
                        },
                        dots: true,
                        onColor: locked ? nil : { name in
                            let page = String(pageId.split(separator: " ").first ?? "")
                            update(id, .pageLink(id: id, name.map { page + " " + $0 } ?? page))
                            Journal.log("Página: cambia el color de una subpágina")
                        },
                        onMove: locked ? nil : { doc.flush(); model.moving = MoveRequest(id: String(pageId.split(separator: " ").first ?? "")) },
                        onDuplicate: locked ? nil : { doc.flush(); model.duplicate(String(pageId.split(separator: " ").first ?? "")) }) {
                PageLinkRow(pageId: pageId)
                    .environment(\.blockDragId, id.uuidString)
            }
        case .widget(let id, let kind):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: "Quitar este bloque de la página", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                        onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place), onWrap: wrapAction(id, place), bare: place == .box) {
                PageWidget(kind: kind, doc: doc, locked: locked)
                    .environment(\.blockDragId, id.uuidString)
            }
        case .link(let id, let name, let target):
            // Un enlace no lleva asa: se coge de cualquier parte, y su menú está en el botón derecho.
            AccessTile(item: ProjectAccess(id: id.uuidString, name: name, target: target), locked: locked, onRemove: { remove(id) },
                       menu: place == .top
                           ? [("Meter en un cubo", { wrap(id) }), ("Poner al lado del bloque de arriba", { beside(id) })]
                           : [(leaveTitle(place), { leave(id) })])
                .environment(\.blockDragId, id.uuidString)
                .frame(maxWidth: place == .top ? 150 : .infinity, alignment: .leading)
                .padding(.leading, place == .top ? 36 : 0)
        case .note(let id, let kind, let head, let text, let open):
            BlockChrome(onAdd: addAction(id, place), deleteTitle: kind == "destacado" ? "Eliminar el destacado" : "Eliminar el desplegable",
                        onUp: { shift(id, -1) }, onDown: { shift(id, 1) }, onDelete: { remove(id) },
                        dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place)) {
                NoteBlock(kind: kind, head: head, text: text, open: open, editable: !locked) { newHead, newText, newOpen in
                    update(id, .note(id: id, kind: kind, head: newHead, text: newText, open: newOpen))
                }
            }
        case .text, .row, .box:
            EmptyView()
        }
    }

    /// Lo de dentro de un cubo, en trozos: los enlaces seguidos van juntos en rejilla; lo demás, cada cosa en su línea.
    private func chunks(_ items: [Segment]) -> [[Segment]] {
        var out: [[Segment]] = []
        for item in items {
            if item.isLink, let last = out.last, last.first?.isLink == true { out[out.count - 1].append(item) } else { out.append([item]) }
        }
        return out
    }

    /// Cualquier bloque: un cubo (con lo que lleva dentro) o un bloque suelto.
    @ViewBuilder
    private func chrome(_ seg: Segment, _ place: Place) -> some View {
        if case .box(let id, let title, let items) = seg {
        BlockChrome(onAdd: addAction(id, place), deleteTitle: "Deshacer el cubo (lo de dentro se queda en la página)", onUp: { shift(id, -1) }, onDown: { shift(id, 1) },
                    onDelete: { unbox(id) },
                    dragId: id.uuidString, onBeside: besideAction(id, place), onLeaveRow: leaveAction(id, place), leaveTitle: leaveTitle(place)) {
            ProjectBlock(key: "cubo-" + doc.id + "-" + title, title: title, note: items.isEmpty ? "" : "\(items.count)",
                         onRename: locked ? nil : { rename(id, $0) }) {
                if !locked {
                    boxMenu(id)
                    Button { unbox(id) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help("Quitar el cubo: lo de dentro se queda en la página, en este sitio")
                }
            } content: {
                if items.isEmpty {
                    Text("Cubo vacío. Añade cosas con «Añadir» o arrastra bloques aquí dentro.").font(.callout).foregroundStyle(.tertiary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(chunks(items), id: \.first?.id) { chunk in
                            if chunk.first?.isLink == true {
                                AdaptiveGrid(minimum: 110, spacing: 8) {
                                    ForEach(chunk) { item in placed(item.id, leaf(item, .box)) }
                                }
                            } else {
                                ForEach(chunk) { item in
                                    placed(item.id, leaf(item, .box)).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
            .environment(\.blockDragId, id.uuidString)
        }
        } else {
            leaf(seg, place)
        }
    }

    /// «Añadir» de un cubo: crear algo dentro o meter una subpágina que ya existe.
    private func boxMenu(_ id: UUID) -> some View {
        Menu {
            Button("Página nueva") { addToBox(id, .page) }
            Button("Tablero") { addToBox(id, .board) }
            Button("Base de datos") { addToBox(id, .database) }
            Button("Cuentas") { addToBox(id, .budget) }
            Button("Pizarra") { addToBox(id, .whiteboard) }
            Button("Tabla") { addToBox(id, .table) }
            Button("Semana en blanco") { addToBox(id, .week) }
            Divider()
            Button("Carpeta o archivo…") { addToBox(id, .folder) }
            Button("Programa…") { addToBox(id, .app) }
            Button("Enlace web…") { addToBox(id, .web) }
            Divider()
            Button("Editado hace poco") { addToBox(id, .recent) }
            let kids = doc.children.filter { !$0.archived }
            if !kids.isEmpty {
                Divider()
                Menu("Meter una subpágina") {
                    ForEach(kids) { kid in Button(kid.displayTitle) { addExisting(kid, to: id) } }
                }
            }
        } label: { Label("Añadir", systemImage: "plus") }
        .menuStyle(.borderlessButton).fixedSize()
    }

    /// Lo que cada bloque necesita para dejarse llevar: dónde está, la marca de destino y seguir al puntero.
    /// `margin`: el aire que el bloque deja alrededor de lo que se ve (una tabla, para las asas de sus columnas).
    private func placed<V: View>(_ id: UUID, _ view: V, margin: EdgeInsets = EdgeInsets()) -> some View {
        view
            .background(GeometryReader { geo in
                Color.clear.preference(key: BlockFrames.self, value: [id: geo.frame(in: .named(Self.space))])
            })
            .overlay { pickMark(id, margin: margin) }
            .overlay { dropMark(id) }
            .opacity(dragId == id ? 0.35 : 1)
    }

    /// El fondo verde suave de un bloque elegido junto a otros: igual que el de las líneas de texto elegidas,
    /// de lado a lado de la columna y empezando donde empieza lo que se ve (no en el asa de la izquierda).
    @ViewBuilder
    private func pickMark(_ id: UUID, margin: EdgeInsets = EdgeInsets()) -> some View {
        if pick.keys.contains(PagePieces.Key(seg: id, line: nil)) {
            // Las líneas de texto miden lo que su caja menos los márgenes de los lados, sin pasar de la columna.
            let wide = frameBox.width > 0 ? min(column, frameBox.width - MarkdownTextView.gutter * 2) : column
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 4).fill(Theme.green.opacity(0.16))
                    .frame(width: wide + 12, height: max(geo.size.height - margin.top - margin.bottom + 12, 12))
                    .offset(x: 40 + margin.leading - 6, y: margin.top - 6)
            }
            .allowsHitTesting(false)
        }
    }

    /// La marca verde que dice dónde caería lo que se lleva en la mano: una raya en un borde, o el cubo entero.
    @ViewBuilder
    private func dropMark(_ id: UUID) -> some View {
        if dragId != nil, target == id {
            if zone == .inside {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green, lineWidth: 2.5).allowsHitTesting(false)
            } else {
                let side = zone == .left || zone == .right
                let edge: Alignment = zone == .left ? .leading : zone == .right ? .trailing : zone == .above ? .top : .bottom
                // Solo una raya en el borde donde caerá, como en Notion: nada que parezca un bloque que no está.
                RoundedRectangle(cornerRadius: 2).fill(Theme.green)
                    .frame(width: side ? 4 : nil, height: side ? nil : 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
                    .offset(x: zone == .left ? -5 : zone == .right ? 5 : 0, y: zone == .above ? -5 : zone == .below ? 5 : 0)
                    .allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shown >= segments.count ? segments : Array(segments.prefix(shown))) { seg in
                switch seg {
                case .text(let id, let t):
                    MarkdownEditor(
                        text: Binding(get: { t }, set: { update(id, .text(id: id, $0)) }),
                        reloadToken: 0,
                        resolveImage: { [weak store = model.store] path in store?.resolve(markdownPath: path) },
                        saveImage: { [weak store = model.store] data, name in try? store?.saveAttachment(data: data, name: name) },
                        onInsertBlock: { kind, location in insert(kind, in: id, at: location) },
                        onMoveOut: { line, direction in moveOut(line, from: id, direction: direction) },
                        editable: !locked,
                        compactWhenEmpty: segments.count > 1 && segments.first?.id == id,
                        // Un hueco vacío entre dos bloques se quita borrando. El último se queda: es el sitio para escribir
                        // después. El primero también se queda, pero borrar en él lo cierra (ver `closeTop`).
                        onDeleteEmpty: segments.last?.id == id ? nil : segments.first?.id == id ? { closeTop() } : { remove(id) },
                        onDropFiles: { urls in linkFiles(urls, after: id) },
                        segmentKey: id,
                        onType: { new, reshaped in typed(id, new, reshaped: reshaped) },
                        onPick: locked ? nil : { pickRequest($0, in: id) },
                        onPasteBlocks: locked ? nil : { md, range in pasteBlocks(md, into: id, range: range) },
                        sweepUp: segments.first?.id != id,
                        sweepDown: segments.last?.id != id
                    )
                    .frame(maxWidth: column + MarkdownTextView.gutter * 2, alignment: .leading)
                    .id(id)
                case .table(let id, _):
                    placed(id, chrome(seg, .top), margin: TableGridView.gridMargin)
                        .padding(.vertical, 6)
                        .padding(.leading, MarkdownTextView.gutter - 40 - TableGridView.marginX)
                        .disabled(locked)
                case .database(let id, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 8)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                        .disabled(locked)
                case .code(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 6)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .pageLink(let id, _):
                    placed(id, chrome(seg, .top))
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .link(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .note(let id, _, _, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 4)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .widget(let id, _), .box(let id, _, _):
                    placed(id, chrome(seg, .top))
                        .padding(.vertical, 5)
                        .padding(.leading, MarkdownTextView.gutter - 40)
                        .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                case .row(let rowId, let items):
                    // Varios bloques en la misma fila, a partes iguales: cada uno tiene su sitio y no se pisan.
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(items) { item in
                            placed(item.id, chrome(item, .row))
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .overlay { pickMark(rowId) }
                    .padding(.vertical, 5)
                    .padding(.leading, MarkdownTextView.gutter - 40)
                    .frame(maxWidth: column + MarkdownTextView.gutter, alignment: .leading)
                }
            }
            if shown < segments.count {
                Color.clear.frame(height: 1)
                    .onAppear { DispatchQueue.main.async { shown = Int.max } }
            }
        }
        // Carpetas, archivos o programas arrastrados desde el Finder se quedan como enlaces: dentro del cubo
        // sobre el que caigan, o junto al bloque más cercano.
        .dropDestination(for: URL.self) { urls, location in
            let files = urls.filter(\.isFileURL)
            Journal.log("Página: se sueltan fuera del texto \(urls.count) cosas (\(files.count) archivos)" + (locked ? "; la página está bloqueada" : ""))
            guard !locked, !files.isEmpty else { return false }
            linkFiles(files, at: location)
            return true
        }
        // Dónde empiezan los bloques dentro de la ventana: con eso, el punto del arrastre se pasa a coordenadas de
        // la ventana (para la etiqueta y para saber si está sobre la barra lateral).
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { BlockGhost.shared.origin = geo.frame(in: .global).origin; frameBox.width = geo.size.width }
                .onChange(of: geo.frame(in: .global).origin) { _, now in BlockGhost.shared.origin = now }
                .onChange(of: geo.size.width) { _, now in frameBox.width = now }
        })
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(BlockFrames.self) { frameBox.frames = $0 }
        .environment(\.blockDrag, locked ? nil : BlockDrag(changed: dragChanged, moved: dragMoved, ended: dragEnded))
        .environment(\.blockPickTap, locked ? nil : { (key: String) -> Bool in pickTap(key) })
        .onAppear {
            reload()
            pick.act = { pickAct($0) }
            pick.onHandle = { onHandle($0) }
            pick.onPress = { pressed($0) }
            pick.spots = { currentSpots() }
            pick.listen()
            BlockPick.latest = pick
        }
        .onDisappear {
            pick.clear()
            pick.deafen()
        }
        .onChange(of: doc.reloadToken) {
            pick.clear()
            reload()
        }
    }

    // MARK: Arrastrar

    /// Busca un bloque esté donde esté: suelto, en una fila o en un cubo.
    private static func find(_ id: UUID, in list: [Segment]) -> Segment? {
        for seg in list {
            if seg.id == id { return seg }
            switch seg {
            case .row(_, let items), .box(_, _, let items):
                if let got = find(id, in: items) { return got }
            default: break
            }
        }
        return nil
    }

    /// Cómo se llama lo que se arrastra, para la etiqueta que sigue al puntero.
    private func ghostLabel(_ seg: Segment) -> (String, String) {
        switch seg {
        case .box(_, let title, let items): return ("\(title) · \(items.count)", "shippingbox")
        case .link(_, let name, _): return (name, "link")
        case .pageLink(_, let ref): return (model.byId[String(ref.split(separator: " ").first ?? "")]?.displayTitle ?? "Página", "doc")
        case .database(_, let dbId): return (model.byId[dbId]?.displayTitle ?? "Base de datos", "tablecells")
        case .table(_, let rows): return SimpleTable.isWeek(rows) ? ("Semana en blanco", "calendar") : ("Tabla", "tablecells")
        case .code: return ("Código", "chevron.left.forwardslash.chevron.right")
        case .note(_, let kind, let head, _, _): return (kind == "destacado" ? "Destacado" : (head.isEmpty ? "Desplegable" : head), kind == "destacado" ? "lightbulb" : "chevron.right.square")
        case .widget: return ("Editado hace poco", "clock")
        default: return ("Bloque", "square.on.square")
        }
    }

    private func dragChanged(_ key: String, _ value: DragGesture.Value) {
        dragMoved(key, to: value.location)
    }

    private func dragMoved(_ key: String, to point: CGPoint) {
        guard let id = UUID(uuidString: key), let moving = Self.find(id, in: segments) else { return }
        let ghost = BlockGhost.shared
        if dragId != id {
            dragId = id
            (ghost.label, ghost.symbol) = ghostLabel(moving)
            if let top = topId(id), pick.keys.contains(PagePieces.Key(seg: top, line: nil)), pick.count > 1 {
                (ghost.label, ghost.symbol) = ("\(pick.count) cosas elegidas", "square.stack")
            } else if !pick.isEmpty {
                // Se arrastra otra cosa: lo elegido se suelta.
                pick.clear()
            }
            Journal.log("Página: empieza a arrastrar «\(ghost.label)»")
            // Cerca del borde de arriba o de abajo, la página se desplaza sola; lo arrastrado sigue bajo el puntero.
            DragAutoScroll.shared.start { dy in
                guard let last = BlockGhost.shared.local else { return }
                dragMoved(key, to: CGPoint(x: last.x, y: last.y + dy))
            }
        }
        ghost.local = point
        let global = CGPoint(x: point.x + ghost.origin.x, y: point.y + ghost.origin.y)
        ghost.point = global
        // Una subpágina o base de datos sobre el borde de arriba o de abajo de una página de la barra lateral: al
        // soltar queda encima o debajo de ella, a su mismo nivel (así se saca arriba del todo), como en Notion.
        if let spot = sidePlace(moving, at: global) {
            if sideSpot != spot {
                sideSpot = spot
                sideTarget = nil
                model.drag.dropTarget = spot
                let name: String = model.byId[spot.id]?.displayTitle ?? ""
                ghost.hint = spot.zone == .before ? "Encima de «\(name)»" : "Debajo de «\(name)»"
            }
            if target != nil { target = nil }
            clearTextDrop()
            return
        } else if sideSpot != nil {
            sideSpot = nil
            model.drag.dropTarget = nil
            ghost.hint = nil
        }
        // Sobre una página de la barra lateral: al soltar, el bloque se va a esa página.
        if let side = SidebarTargets.shared.hit(global), canSend(moving, to: side) {
            if sideTarget != side {
                sideTarget = side
                model.drag.dropTarget = SidebarDrop(id: side, zone: .inside)
                ghost.hint = "Llevar a «\(model.byId[side]?.displayTitle ?? "")»"
            }
            if target != nil { target = nil }
            clearTextDrop()
            return
        } else if SidebarTargets.shared.hitsRoot(global), Self.loosePage(moving) != nil {
            // Debajo de la última página de la barra lateral: una subpágina o base de datos sale arriba del todo.
            // Solo una suelta: de una fila con más cosas se perdería lo demás.
            if sideTarget != "" {
                sideTarget = ""
                model.drag.dropTarget = SidebarDrop.rootEnd
                ghost.hint = "Sacar arriba del todo"
            }
            if target != nil { target = nil }
            clearTextDrop()
            return
        } else if sideTarget != nil {
            sideTarget = nil
            model.drag.dropTarget = nil
            ghost.hint = nil
        }
        // Lo que lleva dentro el propio cubo que se arrastra no cuenta como destino.
        var own: Set<UUID> = [id]
        if case .box(_, _, let items) = moving { own.formUnion(items.map(\.id)) }
        var now: Zone
        var hitKey: UUID
        var hint: String? = nil
        // Lo que está dentro de algún cubo.
        var inner: Set<UUID> = []
        func collect(_ list: [Segment]) {
            for seg in list {
                if case .box(_, _, let items) = seg { inner.formUnion(items.map(\.id)) }
                if case .row(_, let items) = seg { collect(items) }
            }
        }
        collect(segments)
        // Dentro de un cubo las cosas van en lista (los enlaces, en rejilla): respecto a una de ellas solo hay
        // «antes» o «después», según a qué mitad apunte el puntero.
        func beside(_ item: Segment, _ r: CGRect) -> Zone {
            item.isLink ? (point.x < r.midX ? .left : .right) : (point.y < r.midY ? .above : .below)
        }
        // De todo lo que hay bajo el puntero, lo más pequeño: lo de dentro de un cubo antes que el cubo.
        // Si lo que se lleva es un cubo, lo de dentro de los demás no cuenta: un cubo no entra en otro, y así
        // la marca de destino sale siempre en el cubo entero, no en algo de su interior.
        let hits = frames.filter { !own.contains($0.key) && $0.value.contains(point) && !(moving.isBox && inner.contains($0.key)) }
        if let hit = hits.min(by: { $0.value.width * $0.value.height < $1.value.width * $1.value.height }) {
            clearTextDrop()
            let r = hit.value
            let fx = (point.x - r.minX) / max(1, r.width)
            let fy = (point.y - r.minY) / max(1, r.height)
            let found = Self.find(hit.key, in: segments)
            hitKey = hit.key
            if case .pageLink(_, let ref)? = found, fy > 0.22, fy < 0.78, point.x - r.minX > 30,
               canSend(moving, to: String(ref.split(separator: " ").first ?? "")) {
                // Sobre una subpágina, por el centro: el bloque se mete dentro de esa página (como en Notion).
                // Por su borde de arriba o de abajo sigue siendo «encima» o «debajo».
                now = .inside
                hint = "Meter en «\(model.byId[String(ref.split(separator: " ").first ?? "")]?.displayTitle ?? "")»"
            } else if moving.isPlain, inner.contains(hit.key), let found {
                now = beside(found, r)
            } else if moving.isPlain, case .box(_, _, let items)? = found {
                // Un bloque sobre un cubo: pegado a un borde, al lado del cubo; por dentro, dentro.
                now = fx < 0.08 ? .left : (fx > 0.92 ? .right : (point.y - r.minY < 8 ? .above : (r.maxY - point.y < 8 ? .below : .inside)))
                if now == .inside {
                    // …y dentro, en el sitio al que se apunta: junto a lo que quede más cerca del puntero
                    // (aunque el puntero esté en un hueco entre dos cosas, en la cabecera o en el margen).
                    let others = items.filter { !own.contains($0.id) }.compactMap { item in frames[item.id].map { (item, $0) } }
                    func far(_ r: CGRect) -> CGFloat {
                        let dx = max(r.minX - point.x, 0, point.x - r.maxX), dy = max(r.minY - point.y, 0, point.y - r.maxY)
                        return dx * dx + dy * dy
                    }
                    if let near = others.min(by: { far($0.1) < far($1.1) }) {
                        hitKey = near.0.id
                        now = beside(near.0, near.1)
                    }
                }
            } else if moving.isBox, found?.isBox == true {
                // Un cubo sobre otro: la franja de arriba y la de abajo lo ponen encima o debajo; el resto, al lado
                // (la mitad izquierda o la derecha). Así ponerlos juntos, que es lo más habitual, no pide puntería.
                let edge = min(26, r.height * 0.28)
                now = point.y - r.minY < edge ? .above : (r.maxY - point.y < edge ? .below : (fx < 0.5 ? .left : .right))
            } else {
                // Entre bloques sueltos lo normal es cambiar el orden: encima o debajo. «Al lado» solo si se
                // apunta de verdad a un borde (una franja corta, no una quinta parte de un bloque ancho).
                let band = min(56, r.width * 0.2)
                now = point.x - r.minX < band ? .left : (r.maxX - point.x < band ? .right : (fy < 0.5 ? .above : .below))
            }
        } else if let place = windowPoint(global), let drop = MarkdownTextView.blockDrop(windowPoint: place.point, in: place.window) {
            // Sobre un texto: cae entre dos de sus líneas, justo donde se apunta (la raya verde lo marca).
            textDrop = drop
            if target != nil { target = nil }
            if ghost.hint != nil { ghost.hint = nil }
            return
        } else {
            clearTextDrop()
            // En un hueco (márgenes): va encima o debajo del bloque suelto más cercano. Así siempre hay destino
            // y las cosas se pueden sacar de un cubo soltándolas fuera.
            func gap(_ r: CGRect) -> CGFloat { point.y < r.minY ? r.minY - point.y : (point.y > r.maxY ? point.y - r.maxY : 0) }
            guard let near = frames.filter({ !own.contains($0.key) && !inner.contains($0.key) }).min(by: { gap($0.value) < gap($1.value) }) else {
                if target != nil { target = nil }
                return
            }
            hitKey = near.key
            now = point.y < near.value.midY ? .above : .below
        }
        if target != hitKey || zone != now { target = hitKey; zone = now }
        if ghost.hint != hint { ghost.hint = hint }
    }

    private func clearTextDrop() {
        if textDrop != nil { textDrop = nil }
        MarkdownTextView.clearBlockDrop()
    }

    /// Un punto de la ventana medido desde arriba a la izquierda (como lo da SwiftUI), en coordenadas de AppKit.
    private func windowPoint(_ global: CGPoint) -> (window: NSWindow, point: NSPoint)? {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first, let content = window.contentView else { return nil }
        let y: CGFloat = content.isFlipped ? global.y : content.bounds.height - global.y
        return (window, content.convert(NSPoint(x: global.x, y: y), to: nil))
    }

    private enum Dropped { case placed, around, no }

    /// Coloca `moved` respecto a `target`. «around» quiere decir que hay que ponerlo antes o después del contenedor.
    private static func drop(_ moved: Segment, on target: UUID, _ zone: Zone, in list: inout [Segment], _ place: Place) -> Dropped {
        for i in list.indices {
            if list[i].id == target {
                switch zone {
                case .inside:
                    guard case .box(let bid, let title, let items) = list[i], moved.isPlain else { return .no }
                    list[i] = .box(id: bid, title: title, items + [moved])
                    return .placed
                case .left, .right:
                    switch place {
                    case .top:
                        list[i] = .row(id: UUID(), zone == .left ? [moved, list[i]] : [list[i], moved])
                    case .row:
                        guard list.count < 3 else { return .no }
                        list.insert(moved, at: zone == .left ? i : i + 1)
                    case .box:
                        // Dentro de un cubo las cosas van una debajo de otra.
                        guard moved.isPlain else { return .around }
                        list.insert(moved, at: zone == .left ? i : i + 1)
                    }
                    return .placed
                case .above, .below:
                    switch place {
                    case .top:
                        list.insert(moved, at: zone == .above ? i : i + 1)
                        return .placed
                    case .row:
                        return .around
                    case .box:
                        guard moved.isPlain else { return .around }
                        list.insert(moved, at: zone == .above ? i : i + 1)
                        return .placed
                    }
                }
            }
            var result = Dropped.no
            switch list[i] {
            case .row(let rid, var items):
                result = drop(moved, on: target, zone, in: &items, .row)
                if result == .placed { list[i] = .row(id: rid, items) }
            case .box(let bid, let title, var items):
                result = drop(moved, on: target, zone, in: &items, .box)
                if result == .placed { list[i] = .box(id: bid, title: title, items) }
            default:
                continue
            }
            if result == .placed { return .placed }
            if result == .around {
                // Solo arriba del todo hay sitio «antes o después»; más adentro se sigue subiendo.
                guard place == .top else { return .around }
                list.insert(moved, at: zone == .above || zone == .left ? i : i + 1)
                return .placed
            }
        }
        return .no
    }

    /// Las subpáginas y bases de datos que van dentro de un bloque (él mismo, o lo que lleve un cubo o una fila).
    private static func children(in seg: Segment) -> [String] {
        switch seg {
        case .pageLink(_, let ref): return [String(ref.split(separator: " ").first ?? "")]
        case .database(_, let id): return [id]
        case .row(_, let items), .box(_, _, let items): return items.flatMap { children(in: $0) }
        default: return []
        }
    }

    /// La subpágina o base de datos que es este bloque, si va suelta (no en un cubo ni en una fila con más cosas).
    private static func loosePage(_ seg: Segment) -> String? {
        switch seg {
        case .pageLink(_, let ref): return String(ref.split(separator: " ").first ?? "")
        case .database(_, let id): return id
        default: return nil
        }
    }

    /// Dónde quedaría en la barra lateral una subpágina suelta que se lleva por encima de ella: encima o debajo de la
    /// página bajo el puntero. nil si no va por el borde de una fila (por el centro es meterla dentro), o si
    /// quedaría otra vez en esta misma página.
    private func sidePlace(_ moving: Segment, at point: CGPoint) -> SidebarDrop? {
        guard let child = Self.loosePage(moving), let spot = SidebarTargets.shared.locate(point),
              let drop = model.sidebarDrop(moving: child, over: spot.id, at: spot.fraction, inside: canSend(moving, to: spot.id)),
              drop.zone != .inside, model.byId[drop.id]?.parent != doc.id else { return nil }
        return drop
    }

    /// Saca de esta página una subpágina o base de datos y la deja encima o debajo de otra página de la barra
    /// lateral, a su nivel: arriba del todo o dentro de otra página.
    private func placeInSidebar(_ id: UUID, _ spot: SidebarDrop) {
        var list = segments
        guard let moved = Self.take(id, from: &list), let child = Self.loosePage(moved) else { return }
        Journal.log("Página: lleva «\(ghostLabel(moved).0)» " + (spot.zone == .before ? "encima de" : "debajo de") + " una página de la barra lateral")
        withAnimation(.snappy(duration: 0.2)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
        doc.flush()
        model.place(child, relativeTo: spot.id, zone: spot.zone)
    }

    /// ¿Se puede llevar este bloque a esa página? No a sí misma, ni a una base de datos, ni dentro de algo suyo.
    private func canSend(_ seg: Segment, to page: String) -> Bool {
        guard page != doc.id, let host = model.byId[page], !host.isDatabase, !host.isWhiteboard, !host.isLocked else { return false }
        return Self.children(in: seg).allSatisfy { $0 != page && !model.isDescendant(page, of: $0) }
    }

    /// Lleva un bloque a otra página: sale de esta y aparece al final de aquella.
    private func send(_ id: UUID, to page: String) {
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        Journal.log("Página: lleva «\(ghostLabel(moved).0)» " + (page.isEmpty ? "arriba del todo" : "a otra página de la barra lateral"))
        withAnimation(.snappy(duration: 0.2)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
        doc.flush()
        if page.isEmpty {
            // Arriba del todo: deja de colgar de ninguna página.
            for child in Self.children(in: moved) { model.move(child, into: nil) }
        } else {
            model.send(markdown: Segments.serialize([moved]), adopting: Self.children(in: moved), to: page)
        }
    }

    private func dragEnded(_ key: String) {
        DragAutoScroll.shared.stop()
        // Un bloque elegido junto a otros: se mueve todo lo elegido.
        if let id = UUID(uuidString: key), let top = topId(id), pick.keys.contains(PagePieces.Key(seg: top, line: nil)), pick.count > 1 {
            endPickedDrag()
            return
        }
        if let spot = sideSpot, let id = UUID(uuidString: key) {
            sideSpot = nil
            model.drag.dropTarget = nil
            BlockGhost.shared.hint = nil
            BlockGhost.shared.point = nil
            withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
            placeInSidebar(id, spot)
            return
        }
        if let side = sideTarget, let id = UUID(uuidString: key) {
            sideTarget = nil
            model.drag.dropTarget = nil
            BlockGhost.shared.hint = nil
            BlockGhost.shared.point = nil
            withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
            send(id, to: side)
            return
        }
        let intoText = textDrop
        clearTextDrop()
        defer {
            BlockGhost.shared.point = nil
            withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
        }
        // Soltado sobre un texto: el texto se parte por esa línea y el bloque queda en medio.
        if let intoText, let id = UUID(uuidString: key) {
            var list = segments
            guard let moved = Self.take(id, from: &list) else { return }
            list = Self.tidy(list)
            guard let i = list.firstIndex(where: { $0.id == intoText.key }), case .text(_, let t) = list[i] else {
                Journal.log("Página: suelta sobre un texto que ya no está en su sitio; no se mueve nada")
                return
            }
            let ns = t as NSString
            let cut = min(max(0, intoText.location), ns.length)
            let before = ns.substring(to: cut).trimmingCharacters(in: .newlines)
            let after = ns.substring(from: cut).trimmingCharacters(in: .newlines)
            var pieces: [Segment] = [moved]
            if !before.isEmpty { pieces.insert(.text(id: UUID(), before), at: 0) }
            if !after.isEmpty { pieces.append(.text(id: UUID(), after)) }
            list.replaceSubrange(i...i, with: pieces)
            Journal.log("Página: deja «\(ghostLabel(moved).0)» entre dos líneas de un texto")
            withAnimation(.snappy(duration: 0.22)) { segments = Segments.normalized(Self.tidy(list)) }
            commit()
            return
        }
        if let p = BlockGhost.shared.point, SidebarTargets.shared.visible.contains(p) {
            let t = SidebarTargets.shared
            Journal.log("Página: suelta sobre la barra lateral sin página debajo (puntero \(Int(p.x)),\(Int(p.y)); barra \(Int(t.visible.minX))-\(Int(t.visible.maxX)) × \(Int(t.visible.minY))-\(Int(t.visible.maxY)); filas \(t.rows.count); origen \(Int(t.origin.y)))")
        }
        guard let id = UUID(uuidString: key), let target, target != id else {
            Journal.log("Página: suelta lo que arrastraba sin destino (no estaba sobre otro bloque)")
            return
        }
        // Soltado dentro de una subpágina: se va a esa página.
        if zone == .inside, case .pageLink(_, let ref)? = Self.find(target, in: segments) {
            send(id, to: String(ref.split(separator: " ").first ?? ""))
            return
        }
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        // Al sacar el bloque su fila puede haberse deshecho: el destino se busca ya sobre la lista limpia.
        list = Self.tidy(list)
        guard Self.drop(moved, on: target, zone, in: &list, .top) == .placed else {
            Journal.log("Página: ahí no cabe (una fila admite tres como mucho, y un cubo no va dentro de otro)")
            return
        }
        let how = zone == .inside ? "dentro de" : zone == .left ? "a la izquierda de" : zone == .right ? "a la derecha de" : zone == .above ? "encima de" : "debajo de"
        let over = Self.find(target, in: segments).map { ghostLabel($0).0 } ?? "?"
        Journal.log("Página: deja «\(ghostLabel(moved).0)» \(how) «\(over)»")
        withAnimation(.snappy(duration: 0.22)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
    }

    /// Saca un bloque de donde esté (suelto, en una fila o en un cubo) y lo devuelve.
    private static func take(_ id: UUID, from list: inout [Segment]) -> Segment? {
        for i in list.indices {
            if list[i].id == id { return list.remove(at: i) }
            switch list[i] {
            case .row(let rid, var items):
                if let got = take(id, from: &items) { list[i] = .row(id: rid, items); return got }
            case .box(let bid, let title, var items):
                if let got = take(id, from: &items) { list[i] = .box(id: bid, title: title, items); return got }
            default:
                break
            }
        }
        return nil
    }

    /// Cambia un bloque por otros, esté donde esté. Devuelve si lo encontró.
    @discardableResult
    private static func swap(_ id: UUID, in list: inout [Segment], _ change: (Segment) -> [Segment]) -> Bool {
        for i in list.indices {
            if list[i].id == id {
                list.replaceSubrange(i...i, with: change(list[i]))
                return true
            }
            switch list[i] {
            case .row(let rid, var items):
                if swap(id, in: &items, change) { list[i] = .row(id: rid, items); return true }
            case .box(let bid, let title, var items):
                if swap(id, in: &items, change) { list[i] = .box(id: bid, title: title, items); return true }
            default:
                break
            }
        }
        return false
    }

    /// Una fila que se queda con un solo bloque deja de ser fila; vacía, desaparece.
    private static func tidy(_ list: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for seg in list {
            if case .row(_, let items) = seg, items.count < 2 { out.append(contentsOf: items) } else { out.append(seg) }
        }
        return out
    }

    private func apply(_ list: [Segment]) {
        withAnimation(.snappy(duration: 0.22)) { segments = Segments.normalized(Self.tidy(list)) }
        commit()
    }

    // MARK: Soltar cosas del Finder

    private func links(for urls: [URL]) -> [Segment] {
        Journal.log("Página: se sueltan del Finder " + urls.map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))
        return urls.map { .link(id: UUID(), name: $0.deletingPathExtension().lastPathComponent, target: $0.path) }
    }

    /// Soltadas sobre un trozo de texto: los enlaces van justo debajo de él.
    private func linkFiles(_ urls: [URL], after textId: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == textId }) else { return }
        var list = segments
        list.insert(contentsOf: links(for: urls), at: i + 1)
        apply(list)
    }

    /// Soltadas sobre un bloque: dentro del cubo si es un cubo; si no, debajo del bloque más cercano.
    /// Lo soltado desde el Finder fuera del texto: las imágenes se ponen como imágenes; lo demás, como enlaces.
    private func dropped(_ urls: [URL]) -> [Segment] {
        var pictures: [String] = [], rest: [URL] = []
        for url in urls {
            let isImage = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
            if isImage, let data = try? Data(contentsOf: url), let path = try? model.store?.saveAttachment(data: data, name: url.lastPathComponent) {
                pictures.append("![\(url.deletingPathExtension().lastPathComponent)](\(path))")
            } else {
                rest.append(url)
            }
        }
        return (pictures.isEmpty ? [] : [.text(id: UUID(), pictures.joined(separator: "\n"))]) + links(for: rest)
    }

    private func linkFiles(_ urls: [URL], at point: CGPoint) {
        let made = dropped(urls)
        var list = segments
        let hits = frames.filter { $0.value.contains(point) }
        if let box = hits.first(where: { Self.find($0.key, in: segments)?.isBox == true }) {
            Self.swap(box.key, in: &list) { seg in
                if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + made)] }
                return [seg]
            }
        } else {
            let top = Set(segments.map(\.id))
            func gap(_ r: CGRect) -> CGFloat { point.y < r.minY ? r.minY - point.y : (point.y > r.maxY ? point.y - r.maxY : 0) }
            if let near = frames.filter({ top.contains($0.key) }).min(by: { gap($0.value) < gap($1.value) }),
               let i = list.firstIndex(where: { $0.id == near.key }) {
                list.insert(contentsOf: made, at: point.y < near.value.midY ? i : i + 1)
            } else {
                list.append(contentsOf: made)
            }
        }
        apply(list)
    }

    /// Menú «Poner al lado del bloque de arriba»: lo mismo que arrastrarlo a su derecha.
    private func beside(_ id: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        var j = i - 1
        // El texto vacío que haya en medio no cuenta.
        while j >= 0, case .text(_, let t) = segments[j], t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { j -= 1 }
        guard j >= 0, !segments[j].isText else {
            Journal.log("Página: «poner al lado» sin bloque encima (lo de arriba es texto)")
            return
        }
        var list = segments
        let moved = list[i]
        if case .row(let rid, let items) = list[j] {
            guard items.count < 3 else { return }
            list[j] = .row(id: rid, items + [moved])
        } else {
            list[j] = .row(id: UUID(), [list[j], moved])
        }
        list.removeSubrange((j + 1)...i)
        Journal.log("Página: pone un bloque al lado del de arriba")
        apply(list)
    }

    /// Saca un bloque de su fila o de su cubo y lo deja justo debajo.
    private func leave(_ id: UUID) {
        guard let r = segments.firstIndex(where: { $0.id != id && Self.find(id, in: [$0]) != nil }) else { return }
        var list = segments
        guard let moved = Self.take(id, from: &list) else { return }
        list.insert(moved, at: r + 1)
        Journal.log("Página: saca un bloque de su fila o de su cubo")
        apply(list)
    }

    /// Menú «Meter en un cubo»: envuelve el bloque en un cubo nuevo, en el mismo sitio.
    private func wrap(_ id: UUID) {
        var list = segments
        guard Self.swap(id, in: &list, { [.box(id: UUID(), title: "Cubo", [$0])] }) else { return }
        Journal.log("Página: mete un bloque en un cubo nuevo")
        apply(list)
    }

    /// Deshace un cubo: lo que tenía dentro se queda en la página, en su sitio.
    private func unbox(_ id: UUID) {
        var list = segments
        // Si el cubo está en una fila, lo de dentro sale debajo de la fila (en una fila no caben todos).
        if let r = list.firstIndex(where: { if case .row(_, let items) = $0 { return items.contains { $0.id == id } }; return false }),
           case .box(_, _, let items)? = Self.take(id, from: &list) {
            list.insert(contentsOf: items, at: min(r + 1, list.count))
        } else {
            Self.swap(id, in: &list) { seg in
                if case .box(_, _, let items) = seg { return items }
                return [seg]
            }
        }
        Journal.log("Página: deshace un cubo")
        apply(list)
    }

    private func rename(_ id: UUID, _ title: String) {
        var list = segments
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, _, let items) = seg { return [.box(id: bid, title: clean.isEmpty ? "Cubo" : clean, items)] }
            return [seg]
        }
        segments = list
        commit()
    }

    private func addToBox(_ id: UUID, _ kind: EmbedKind) {
        let blocks = makeBlocks(kind)
        guard !blocks.isEmpty else { return }
        var list = segments
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + blocks)] }
            return [seg]
        }
        Journal.log("Página: añade algo dentro de un cubo")
        apply(list)
        model.refresh()
    }

    /// Mete en un cubo una subpágina que ya existe: si ya estaba puesta en la página, se mueve; si no, se pone.
    private func addExisting(_ page: PageMeta, to id: UUID) {
        var list = segments
        func placedId(_ segs: [Segment]) -> UUID? {
            for seg in segs {
                switch seg {
                case .pageLink(let sid, let pid) where pid.split(separator: " ").first.map(String.init) == page.id: return sid
                case .database(let sid, let dbId) where dbId == page.id: return sid
                case .row(_, let items), .box(_, _, let items):
                    if let got = placedId(items) { return got }
                default: break
                }
            }
            return nil
        }
        var block: Segment = page.isDatabase ? .database(id: UUID(), page.id) : .pageLink(id: UUID(), page.id)
        if let old = placedId(list), let taken = Self.take(old, from: &list) { block = taken }
        Self.swap(id, in: &list) { seg in
            if case .box(let bid, let title, let items) = seg { return [.box(id: bid, title: title, items + [block])] }
            return [seg]
        }
        Journal.log("Página: mete «\(page.displayTitle)» en un cubo")
        apply(list)
    }

    private func reload() {
        guard loadedToken != doc.reloadToken || segments.isEmpty else { return }
        loadedToken = doc.reloadToken
        segments = Segments.parse(doc.content)
    }

    private func commit() {
        doc.setContent(Segments.serialize(segments))
    }

    /// Una tecla dentro de un texto de la página. Si el texto no cambia de alto, solo se apunta: ni se repinta la página
    /// ni se rehace su texto entero (eso es lo que hacía lenta cada tecla en páginas largas). Si cambia de alto (una
    /// línea nueva), la página se recoloca como siempre.
    private func typed(_ id: UUID, _ text: String, reshaped: Bool) {
        guard let i = box.list.firstIndex(where: { $0.id == id }), case .text(_, let old) = box.list[i], old != text else { return }
        if reshaped { update(id, .text(id: id, text)); return }
        let list = box
        doc.typing(lineBreak: Self.lineCount(old) != Self.lineCount(text)) { Segments.serialize(list.list) }
        box.list[i] = .text(id: id, text)
    }

    private static func lineCount(_ s: String) -> Int {
        var s = s
        s.makeContiguousUTF8()
        return s.utf8.withContiguousStorageIfAvailable { bytes in bytes.reduce(1) { $1 == 10 ? $0 + 1 : $0 } } ?? s.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }

    private func update(_ id: UUID, _ new: Segment) {
        guard let old = Self.find(id, in: segments), old != new else { return }
        var list = segments
        Self.swap(id, in: &list) { _ in [new] }
        segments = list
        commit()
    }

    /// Abre una línea vacía justo debajo de un bloque, para escribir ahí o dejar un hueco.
    private func addLine(after id: UUID) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        if segments.indices.contains(i + 1), case .text(_, let t) = segments[i + 1] {
            // Ya hay texto debajo: la línea nueva se abre al principio de ese texto (si ya está vacío, es esa).
            if !t.isEmpty { segments[i + 1] = .text(id: UUID(), "\n" + t) }
        } else {
            segments.insert(.text(id: UUID(), ""), at: i + 1)
        }
        commit()
    }

    /// Borrar en la línea vacía de antes del primer bloque: se cierra y el cursor sube al final del título, como en
    /// Notion. La línea no desaparece del todo (es el sitio para escribir antes; Intro en el título la abre otra vez),
    /// pero sin el cursor se queda en una franja fina y el primer bloque sube hasta el título.
    private func closeTop() {
        Journal.log("Página: borra la línea vacía de arriba; el cursor sube al título")
        doc.titleRequest.send()
    }

    private func remove(_ id: UUID) {
        var list = segments
        _ = Self.take(id, from: &list)
        segments = Segments.normalized(Self.tidy(list))
        commit()
    }

    /// Sube o baja un bloque (tabla o base de datos) una línea de texto, como en Notion.
    private func shift(_ id: UUID, _ delta: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard segments.indices.contains(j), case .text(let tid, let t) = segments[j] else { return }
        var ls = t.components(separatedBy: "\n")
        while ls.count > 1, (delta < 0 ? ls.last : ls.first)?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            if delta < 0 { ls.removeLast() } else { ls.removeFirst() }
        }
        guard !(ls.count == 1 && ls[0].trimmingCharacters(in: .whitespaces).isEmpty) else {
            // No hay texto que saltar: se cruza con el bloque siguiente
            if segments.indices.contains(j + delta) { segments.swapAt(i, j + delta); segments = Segments.normalized(segments); commit() }
            return
        }
        let moved = delta < 0 ? ls.removeLast() : ls.removeFirst()
        segments[j] = .text(id: tid, ls.joined(separator: "\n"))
        // la línea saltada va al otro lado del bloque
        let other = i - delta
        if segments.indices.contains(other), case .text(let oid, let ot) = segments[other] {
            segments[other] = .text(id: oid, delta < 0 ? moved + "\n" + ot : ot + "\n" + moved)
        } else {
            segments.insert(.text(id: UUID(), moved), at: delta < 0 ? i + 1 : i)
        }
        segments = Segments.normalized(segments)
        commit()
    }

    /// Una línea que se ha arrastrado fuera de su trozo de texto: pasa al texto que hay al otro lado del bloque.
    private func moveOut(_ line: String, from id: UUID, direction: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return }
        var j = i + direction
        while segments.indices.contains(j), !segments[j].isText { j += direction }
        if segments.indices.contains(j), case .text(_, let t) = segments[j] {
            let empty = t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Identificador nuevo: así ese trozo se vuelve a pintar con la línea dentro.
            segments[j] = .text(id: UUID(), empty ? line : (direction > 0 ? line + "\n" + t : t + "\n" + line))
        } else if case .text(_, let t) = segments[i], !segments.indices.contains(i + direction) {
            // No hay nada más allá en esa dirección: la línea se queda en este mismo texto, al final (o al principio).
            let empty = t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            segments[i] = .text(id: UUID(), empty ? line : (direction > 0 ? t + "\n" + line : line + "\n" + t))
        } else {
            segments.insert(.text(id: UUID(), line), at: direction > 0 ? segments.count : 0)
        }
        commit()
    }

    /// Los bloques que se han pedido. Casi siempre es uno; al elegir carpetas o programas pueden ser varios.
    private func makeBlocks(_ kind: EmbedKind) -> [Segment] {
        switch kind {
        case .folder, .app:
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.prompt = "Enlazar"
            if kind == .app {
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                panel.allowedContentTypes = [.application]
                panel.canChooseDirectories = false
                panel.message = "Elige los programas que quieres tener a mano en esta página."
            } else {
                panel.canChooseDirectories = true
                panel.canChooseFiles = true
                panel.message = "Elige carpetas o archivos. Se enlazan, no se copian."
            }
            guard panel.runModal() == .OK else { return [] }
            Journal.log("Página: enlaza " + panel.urls.map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))
            return panel.urls.map { .link(id: UUID(), name: $0.deletingPathExtension().lastPathComponent, target: $0.path) }
        case .web:
            let alert = NSAlert()
            alert.messageText = "Enlace web"
            alert.informativeText = "Escribe la dirección. Si quieres, ponle un nombre delante, separado por una coma: «GitHub, github.com/usuario»."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "zerolore.com"
            alert.accessoryView = field
            alert.addButton(withTitle: "Añadir")
            alert.addButton(withTitle: "Cancelar")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return [] }
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
            var name = "", address = typed
            if let comma = typed.lastIndex(of: ","), LinkStore.normalized(String(typed[typed.index(after: comma)...])) != nil {
                name = String(typed[..<comma]).trimmingCharacters(in: .whitespaces)
                address = String(typed[typed.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
            }
            guard let url = LinkStore.normalized(address) else {
                // Antes no pasaba nada y parecía que el botón no iba: ahora se dice por qué.
                let sorry = NSAlert()
                sorry.messageText = "Esa dirección no parece una web"
                sorry.informativeText = "«\(address)» no se ha podido añadir. Prueba con algo como «zerolore.com» o «localhost:5173»."
                sorry.runModal()
                return []
            }
            Journal.log("Página: enlaza la web «\(url.absoluteString)»")
            return [.link(id: UUID(), name: name.isEmpty ? LinkStore.shortHost(url.absoluteString) : name, target: url.absoluteString)]
        default:
            return makeBlock(kind).map { [$0] } ?? []
        }
    }

    /// Crea el bloque que se ha pedido (y la página o base de datos que lleve detrás).
    private func makeBlock(_ kind: EmbedKind) -> Segment? {
        switch kind {
        case .folder, .app, .web:
            return nil
        case .table:
            return .table(id: UUID(), [["Columna 1", "Columna 2", "Columna 3"], ["", "", ""], ["", "", ""]])
        case .week:
            // Un calendario en blanco: los siete días arriba, fijos, y debajo una fila de casillas altas para escribir,
            // que se estira tirando de su borde de abajo. No lleva fechas ni se conecta con nada.
            let head: [String] = SimpleTable.weekdays.map { "{w:150} **\($0)**" }
            let blank = [String](repeating: "", count: 7)
            return .table(id: UUID(), [head] + [blank])
        case .database:
            guard let store = model.store, let db = try? store.create(title: "Base de datos", parent: doc.id, database: true) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .budget:
            guard let store = model.store,
                  let db = try? store.create(title: "Cuentas", parent: doc.id, database: true, icon: "💶", schema: budgetSchema(), view: budgetView) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .board:
            guard let store = model.store,
                  let db = try? store.create(title: "Tablero", parent: doc.id, database: true, icon: "✅", schema: tasksSchema(), view: tasksView) else { return nil }
            return .database(id: UUID(), db.meta.id)
        case .whiteboard:
            guard let store = model.store, let made = try? store.create(title: "Pizarra", parent: doc.id, icon: "🎨"),
                  let page = try? store.update(made.meta.id, { $0.meta.type = "pizarra"; $0.meta.wide = true }) else { return nil }
            return .pageLink(id: UUID(), page.meta.id)
        case .page:
            guard let store = model.store, let page = try? store.create(parent: doc.id) else { return nil }
            return .pageLink(id: UUID(), page.meta.id)
        case .recent:
            return .widget(id: UUID(), "recientes")
        case .box:
            return .box(id: UUID(), title: "Cubo", [])
        case .toggle:
            return .note(id: UUID(), kind: "desplegable", head: "", text: "", open: true)
        case .callout:
            return .note(id: UUID(), kind: "destacado", head: "💡 | gray", text: "", open: true)
        case .code:
            return .code(id: UUID(), lang: "", text: "")
        }
    }

    private func insert(_ kind: EmbedKind, in textId: UUID, at location: Int) {
        guard let i = segments.firstIndex(where: { $0.id == textId }), case .text(_, let t) = segments[i] else { return }
        let ns = t as NSString
        let loc = min(max(0, location), ns.length)
        let before = ns.substring(to: loc).trimmingCharacters(in: .newlines)
        let after = ns.substring(from: loc).trimmingCharacters(in: .newlines)
        let made = makeBlocks(kind)
        guard !made.isEmpty else { return }
        var pieces: [Segment] = made
        if !before.isEmpty { pieces.insert(.text(id: UUID(), before), at: 0) }
        if !after.isEmpty { pieces.append(.text(id: UUID(), after)) }
        segments.replaceSubrange(i...i, with: pieces)
        segments = Segments.normalized(segments)
        commit()
        model.refresh()
    }
}

// MARK: - Varios bloques a la vez

extension PageBlocks {
    /// Las piezas de la página en orden: cada línea de texto y cada bloque.
    private var pieceOrder: [PagePieces.Key] { PagePieces.items(segments).map(\.key) }

    /// El bloque de primer nivel que contiene a `id`: el mismo, o la fila o el cubo donde está.
    private func topId(_ id: UUID) -> UUID? {
        for seg in segments {
            if seg.id == id { return id }
            switch seg {
            case .row(let rid, let items): if items.contains(where: { $0.id == id }) { return rid }
            case .box(let bid, _, let items): if items.contains(where: { $0.id == id }) { return bid }
            default: break
            }
        }
        return nil
    }

    /// La línea donde está el cursor, si se está escribiendo en un texto de esta página.
    private func caretKey() -> PagePieces.Key? {
        guard let tv = NSApp.keyWindow?.firstResponder as? MarkdownTextView, let key = tv.segmentKey,
              segments.contains(where: { $0.id == key }) else { return nil }
        return PagePieces.Key(seg: key, line: tv.caretLine)
    }

    /// Mientras se eligen bloques no hay cursor escribiendo: las teclas van a lo elegido.
    private func dropCaret() {
        if NSApp.keyWindow?.firstResponder is MarkdownTextView { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    func pickRequest(_ req: PickRequest, in textId: UUID) {
        switch req {
        case .extend(let line):
            pick.extend(to: PagePieces.Key(seg: textId, line: line), order: pieceOrder, from: caretKey())
            dropCaret()
        case .toggle(let line):
            pick.toggle(PagePieces.Key(seg: textId, line: line))
            dropCaret()
        case .lines(let range):
            pick.set(Set(range.map { PagePieces.Key(seg: textId, line: $0) }), anchor: PagePieces.Key(seg: textId, line: range.lowerBound))
        case .menu:
            pickMenu()
        case .moveTo(let key, let boundary):
            movePicked(toText: key, boundary: boundary)
        case .release:
            pick.clear()
        case .box(let event):
            guard let window = event.window, let space = pageSpace(in: window) else { return }
            drawBox(from: event, in: window, space, adding: false)
        case .sweep(let line):
            guard let view = NSApp.windows.lazy.compactMap({ MarkdownTextView.pageViews([textId], in: $0).first }).first,
                  let window = view.window, let space = pageSpace(in: window) else { return }
            sweep(from: PagePieces.Key(seg: textId, line: line), in: window, space)
        }
    }

    /// Un clic en la flecha de un bloque: con ⇧ elige hasta él, con ⌘ lo añade o lo quita; si ya está elegido
    /// junto a otros, abre el menú de todo lo elegido. Devuelve si lo ha atendido (si no, sale su menú de siempre).
    func pickTap(_ key: String) -> Bool {
        guard let id = UUID(uuidString: key), let top = topId(id) else { return false }
        let k = PagePieces.Key(seg: top, line: nil)
        let flags = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .shift {
            Journal.log("Página: ⇧+clic en la flecha de un bloque (elegir varios)")
            pick.extend(to: k, order: pieceOrder, from: caretKey())
            dropCaret()
            return true
        }
        if flags == .command {
            Journal.log("Página: ⌘+clic en la flecha de un bloque (elegir varios)")
            pick.toggle(k)
            dropCaret()
            return true
        }
        if pick.keys.contains(k), pick.count > 1 {
            pickMenu()
            return true
        }
        if !pick.isEmpty { pick.clear() }
        return false
    }

    /// ¿El clic cae en una flecha (de una línea o de un bloque)? Esos clics no sueltan lo elegido: los atiende la flecha.
    func onHandle(_ event: NSEvent) -> Bool {
        guard let window = event.window, let content = window.contentView else { return false }
        if MarkdownTextView.gutterHit(event) { return true }
        let inContent = content.convert(event.locationInWindow, from: nil)
        let global = CGPoint(x: inContent.x, y: content.isFlipped ? inContent.y : content.bounds.height - inContent.y)
        let origin = BlockGhost.shared.origin
        let local = CGPoint(x: global.x - origin.x, y: global.y - origin.y)
        return frames.values.contains { $0.contains(local) && local.x < $0.minX + 44 }
    }

    func pickAct(_ action: BlockPick.Action) {
        let keys = pick.keys
        guard !keys.isEmpty else { return }
        switch action {
        case .clear:
            pick.clear()
        case .copy:
            copyPicked()
        case .cut:
            copyPicked()
            deletePicked()
        case .delete:
            let inside = PagePieces.pageIds(keys, in: segments)
            let staying = PagePieces.pageIds(Set(segments.map { PagePieces.Key(seg: $0.id, line: nil) }).subtracting(keys), in: segments)
            deletePicked()
            archiveGone(inside, staying: staying)
        case .duplicate:
            let done = PagePieces.duplicate(keys, in: segments)
            if done.skipped > 0 { Journal.log("Página: al duplicar lo elegido se saltan \(done.skipped) subpáginas o bases de datos (se duplican una a una)") }
            guard !done.keys.isEmpty else { return }
            Journal.log("Página: duplica \(keys.count) cosas elegidas")
            withAnimation(.snappy(duration: 0.22)) { segments = done.segs }
            commit()
            pick.set(done.keys, anchor: nil)
        case .shift(let d):
            guard let done = PagePieces.shift(keys, by: d, in: segments) else { return }
            Journal.log("Página: " + (d < 0 ? "sube" : "baja") + " \(keys.count) cosas elegidas")
            withAnimation(.snappy(duration: 0.18)) { segments = done.segs }
            commit()
            pick.set(done.keys, anchor: nil)
        case .grow(let d):
            let order = pieceOrder
            let chosen = order.indices.filter { keys.contains(order[$0]) }
            guard let lo = chosen.first, let hi = chosen.last else { return }
            let fixed = pick.anchor.flatMap { order.firstIndex(of: $0) } ?? lo
            let moving = fixed == lo ? hi : lo
            let next = max(0, min(order.count - 1, moving + d))
            pick.set(Set(order[min(fixed, next)...max(fixed, next)]), anchor: order[fixed])
        case .edit:
            // Intro: se vuelve a escribir, al final de la primera línea elegida.
            let first = pieceOrder.first { keys.contains($0) && $0.line != nil }
            pick.clear()
            if let first, let line = first.line { MarkdownTextView.focus(segment: first.seg, line: line) }
        case .step(let d):
            let order = pieceOrder
            let chosen = order.indices.filter { keys.contains(order[$0]) }
            guard let lo = chosen.first, let hi = chosen.last else { return }
            let next = d < 0 ? max(0, lo - 1) : min(order.count - 1, hi + 1)
            pick.set([order[next]], anchor: order[next])
        }
    }

    private func copyPicked() {
        let md = PagePieces.markdown(pick.keys, in: segments)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
        Journal.log("Página: copia \(pick.count) cosas elegidas")
    }

    private func deletePicked() {
        let n = pick.count
        let list = PagePieces.delete(pick.keys, in: segments)
        pick.clear()
        withAnimation(.snappy(duration: 0.22)) { segments = list }
        commit()
        Journal.log("Página: quita \(n) cosas elegidas a la vez")
    }

    /// Lo quitado con Borrar se va de verdad, como en Notion: las subpáginas y bases de datos de esta página que iban en
    /// ello pasan al Archivo (de donde se restauran). Si no, como siguen dentro de la página, volverían a salir solas al
    /// final (y la página, al rehacerse, saltaba arriba del todo). Un enlace a una página de otro sitio solo se quita.
    private func archiveGone(_ ids: [String], staying: [String]) {
        let mine = Set(doc.children.map(\.id))
        var gone: [String] = []
        for id in ids where mine.contains(id) && !staying.contains(id) && !gone.contains(id) { gone.append(id) }
        guard !gone.isEmpty else { return }
        Journal.log("Página: lo quitado llevaba \(gone.count) subpáginas o bases de datos: van al Archivo")
        for id in gone { model.setArchived(id, true) }
    }

    /// Lo elegido va entre dos líneas de un texto (el hueco `boundary`; tantas como líneas: al final).
    private func movePicked(toText key: UUID, boundary: Int) {
        guard case .text(_, let t)? = segments.first(where: { $0.id == key }) else { return }
        let count = t.components(separatedBy: "\n").count
        let target: PagePieces.Key? = boundary < count
            ? PagePieces.Key(seg: key, line: max(0, boundary))
            : PagePieces.after(PagePieces.Key(seg: key, line: count - 1), in: segments)
        movePicked(before: target)
    }

    private func movePicked(before target: PagePieces.Key?) {
        guard let done = PagePieces.move(pick.keys, before: target, in: segments) else { return }
        // Soltado donde ya estaba: nada que guardar.
        if done.segs == segments {
            pick.set(done.keys, anchor: nil)
            return
        }
        Journal.log("Página: mueve \(pick.count) cosas elegidas a la vez")
        withAnimation(.snappy(duration: 0.22)) { segments = done.segs }
        commit()
        pick.set(done.keys, anchor: nil)
    }

    /// Se suelta un bloque elegido junto a otros: todo lo elegido va ahí.
    private func endPickedDrag() {
        let intoText = textDrop
        clearTextDrop()
        let toSidebar = sideSpot != nil || sideTarget != nil
        sideSpot = nil
        sideTarget = nil
        model.drag.dropTarget = nil
        BlockGhost.shared.hint = nil
        BlockGhost.shared.point = nil
        let over = target
        let how = zone
        withAnimation(.snappy(duration: 0.2)) { dragId = nil; target = nil }
        if toSidebar {
            Journal.log("Página: varias cosas elegidas no se llevan a otra página arrastrando (se cortan con ⌘X y se pegan allí)")
            return
        }
        if let intoText, case .text(_, let t)? = segments.first(where: { $0.id == intoText.key }) {
            let ns = t as NSString
            let cut = min(max(0, intoText.location), ns.length)
            let boundary = cut >= ns.length ? t.components(separatedBy: "\n").count : ns.substring(to: cut).components(separatedBy: "\n").count - 1
            movePicked(toText: intoText.key, boundary: boundary)
            return
        }
        guard let over, let overTop = topId(over) else {
            Journal.log("Página: suelta lo elegido sin destino (no estaba sobre otro bloque)")
            return
        }
        let k = PagePieces.Key(seg: overTop, line: nil)
        movePicked(before: how == .above || how == .left ? k : PagePieces.after(k, in: segments))
    }

    /// El menú de todo lo elegido.
    private func pickMenu() {
        let n = pick.count
        var items: [PopMenu.Item?] = [
            .init(title: "Subir", symbol: "arrow.up", action: { pickAct(.shift(-1)) }),
            .init(title: "Bajar", symbol: "arrow.down", action: { pickAct(.shift(1)) }),
            .init(title: "Duplicar", symbol: "plus.square.on.square", action: { pickAct(.duplicate) }),
            .init(title: "Copiar", symbol: "doc.on.doc", action: { pickAct(.copy) }),
            .init(title: "Cortar", symbol: "scissors", action: { pickAct(.cut) }),
        ]
        if pick.keys.contains(where: { $0.line != nil }) {
            let turn = MarkdownTextView.turnInto.map { item in
                PopMenu.Item(title: item.0, symbol: item.1, action: { changePickedLines { MarkdownTextView.turned($0, into: item.2) } })
            }
            items.append(.init(title: "Convertir en", symbol: "arrow.triangle.2.circlepath", action: {}, children: turn))
            let colors = [PopMenu.Item(title: "Sin color", symbol: "circle.slash", action: { changePickedLines { MarkdownTextView.colored($0, nil) } })]
                + SimpleTable.palette.map { name, label in
                    PopMenu.Item(title: label, symbol: "circle.fill", action: { changePickedLines { MarkdownTextView.colored($0, name) } })
                }
            items.append(.init(title: "Color", symbol: "paintpalette", action: {}, children: colors))
        }
        items.append(nil)
        items.append(.init(title: n == 1 ? "Eliminar" : "Eliminar las \(n) cosas elegidas", symbol: "trash", action: { pickAct(.delete) }))
        PopMenu.show(items)
    }

    /// «Convertir en» o «Color» en todas las líneas elegidas (los bloques elegidos se quedan como están).
    private func changePickedLines(_ change: (String) -> String) {
        let done = PagePieces.mapLines(pick.keys, in: segments, change)
        Journal.log("Página: cambia el tipo o el color de \(pick.keys.filter { $0.line != nil }.count) líneas elegidas")
        segments = done.segs
        commit()
        pick.set(done.keys, anchor: nil)
    }

    /// Pegar Markdown con bloques dentro de un texto: el texto se parte y los bloques quedan en medio.
    func pasteBlocks(_ md: String, into textId: UUID, range: NSRange) {
        guard let list = PagePieces.paste(md, into: textId, range: range, in: segments) else { return }
        pick.clear()
        withAnimation(.snappy(duration: 0.22)) { segments = list }
        commit()
    }
}

/// Dónde está cada cosa en pantalla, guardado sin que la vista se repinte al cambiar.
final class FrameBox<Key: Hashable> {
    var frames: [Key: CGRect] = [:]
    /// El ancho de todo el conjunto (para que el fondo de un bloque elegido mida lo mismo que el de una línea).
    var width: CGFloat = 0
}

/// La lista de bloques de una página abierta. No avisa sola: quien la cambia decide si la página se repinta.
@MainActor
final class SegmentList: ObservableObject {
    var list: [Segment] = []
}

// MARK: - Elegir con un recuadro (como en Notion)

extension PageBlocks {
    /// Los textos de esta página que se ven en esa ventana.
    private func pageViews(in window: NSWindow) -> [MarkdownTextView] {
        var ids: Set<UUID> = []
        for case .text(let id, _) in segments { ids.insert(id) }
        return MarkdownTextView.pageViews(ids, in: window)
    }

    /// Lo que se desliza de esta página, en esa ventana (nada si la página no está en ella).
    private func pageSpace(in window: NSWindow) -> PageSpace? {
        pageViews(in: window).lazy.compactMap(\.enclosingScrollView).first.map { PageSpace(scroll: $0) }
    }

    /// Dónde empiezan los bloques de la página, en lo que se desliza: en la esquina de su primer texto (la página
    /// siempre empieza por un texto, arriba a la izquierda).
    private func blocksOrigin(_ space: PageSpace, _ views: [MarkdownTextView]) -> CGPoint? {
        guard let first = segments.first, let view = views.first(where: { $0.segmentKey == first.id }) else { return nil }
        return space.rect(window: view.convert(view.bounds, to: nil)).origin
    }

    /// Dónde está un bloque de la página (una fila: todo lo que lleva), en el espacio de los bloques.
    private func blockRect(_ seg: Segment) -> CGRect? {
        if case .row(_, let items) = seg {
            let rects = items.compactMap { frames[$0.id] }
            guard let first = rects.first else { return nil }
            return rects.dropFirst().reduce(first) { $0.union($1) }
        }
        return frames[seg.id]
    }

    /// Cada pieza de la página (cada línea y cada bloque) y dónde se ve, en orden. Lo que aún no está montado no sale.
    private func pieceSpots(_ space: PageSpace, _ views: [MarkdownTextView]) -> [PieceSpot] {
        var byKey: [UUID: MarkdownTextView] = [:]
        for view in views { if let key = view.segmentKey { byKey[key] = view } }
        let origin = blocksOrigin(space, views)
        var out: [PieceSpot] = []
        for seg in segments {
            if case .text(let id, _) = seg {
                guard let view = byKey[id] else { continue }
                for band in view.lineBands() {
                    out.append(PieceSpot(key: PagePieces.Key(seg: id, line: band.line), rect: space.rect(window: view.convert(band.rect, to: nil))))
                }
            } else if let origin, let r = blockRect(seg) {
                out.append(PieceSpot(key: PagePieces.Key(seg: seg.id, line: nil), rect: r.offsetBy(dx: origin.x, dy: origin.y)))
            }
        }
        return out
    }

    /// Para la prueba automática: las piezas de la página abierta tal como se ven ahora.
    func currentSpots() -> [PieceSpot] {
        guard let window = NSApp.windows.first(where: { !pageViews(in: $0).isEmpty }), let space = pageSpace(in: window) else { return [] }
        return pieceSpots(space, pageViews(in: window))
    }

    /// Un clic en la ventana, antes que nadie. Devuelve si lo ha atendido (si no, sigue su camino).
    func pressed(_ event: NSEvent) -> Bool {
        // Bloqueada no se elige nada (se mira en la página: esto se preparó al abrirla y puede haber cambiado).
        guard doc.page?.meta.isLocked != true, let window = event.window, window.attachedSheet == nil else { return false }
        let views = pageViews(in: window)
        guard let scroll = views.first?.enclosingScrollView else { return false }
        let space = PageSpace(scroll: scroll)
        guard space.contains(window: event.locationInWindow) else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // Botón derecho sobre lo elegido: el menú de todo ello (Eliminar, Duplicar, Mover…).
        if event.type == .rightMouseDown {
            guard !pick.isEmpty, onPicked(event, space, views) else { return false }
            Journal.log("Página: botón derecho sobre lo elegido (\(pick.count) cosas)")
            pickMenu()
            return true
        }
        guard event.type == .leftMouseDown else { return false }
        // Sobre lo elegido (fuera de las flechas, que van por su cuenta): arrastrar lo lleva a otro sitio; un clic lo suelta.
        if !pick.isEmpty, flags.isEmpty, !onHandle(event), onPicked(event, space, views) {
            guard PageSpace.dragStarts(event) else {
                Journal.log("Página: clic sobre lo elegido: se deja de elegir")
                return false
            }
            carryPicked(in: window, space, views)
            return true
        }
        // En un hueco de la página: arrastrar dibuja un recuadro que elige lo que toca.
        guard boxCanStart(event, space, views), PageSpace.dragStarts(event) else { return false }
        drawBox(from: event, in: window, space, adding: flags == .shift || flags == .command)
        return true
    }

    /// ¿Empieza aquí un recuadro? En los huecos de la página: el margen derecho, entre un bloque y otro, debajo de todo
    /// y al lado del título; también en el «+» de un bloque (si se arrastra; pulsado sin más, hace lo de siempre). En el
    /// texto no: ahí se selecciona texto. Y en el margen izquierdo de las líneas lo atiende el propio texto (`.box`).
    private func boxCanStart(_ event: NSEvent, _ space: PageSpace, _ views: [MarkdownTextView]) -> Bool {
        let w = event.locationInWindow
        if MarkdownTextView.gutterHit(event) { return false }
        for view in views {
            let p = view.convert(w, from: nil)
            if view.bounds.contains(p) { return p.x >= view.bounds.width - MarkdownTextView.gutter }
        }
        guard let origin = blocksOrigin(space, views) else { return false }
        let p = space.point(window: w)
        for seg in segments where !seg.isText {
            guard let r = blockRect(seg)?.offsetBy(dx: origin.x, dy: origin.y), r.contains(p) else { continue }
            return p.x < r.minX + 16
        }
        // Entre los bloques, o debajo de todos: es un hueco.
        if p.y >= origin.y { return true }
        // Por encima (el título, el icono): solo el margen de la derecha.
        let textRight = origin.x + (views.first?.bounds.width ?? 0) - MarkdownTextView.gutter
        return p.x > textRight
    }

    /// ¿Cae el clic sobre algo elegido? (Cuenta la altura: también el margen de al lado.)
    private func onPicked(_ event: NSEvent, _ space: PageSpace, _ views: [MarkdownTextView]) -> Bool {
        let p = space.point(window: event.locationInWindow)
        return pieceSpots(space, views).contains { pick.keys.contains($0.key) && $0.rect.minY <= p.y && p.y <= $0.rect.maxY }
    }

    /// Arrastrando desde un hueco: un recuadro verde sigue al ratón y lo que toca queda elegido. Con ⇧ o ⌘, se añade
    /// a lo que ya había elegido.
    func drawBox(from event: NSEvent, in window: NSWindow, _ space: PageSpace, adding: Bool) {
        let views = pageViews(in: window)
        let all = pieceSpots(space, views)
        guard !all.isEmpty else { return }
        let start = space.point(window: event.locationInWindow)
        let before = adding ? pick.keys : []
        if !adding { pick.clear() }
        dropCaret()
        let mark = SweepMark()
        space.scroll.addSubview(mark)
        defer { mark.removeFromSuperview() }
        space.follow(window) { p in
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            mark.frame = space.shown(r)
            let touched = PagePieces.touched(all, top: r.minY, bottom: r.maxY)
            let now = before.union(touched)
            if now != pick.keys { pick.set(now, anchor: touched.first ?? pick.anchor) }
        }
        Journal.log("Página: elige \(pick.count) cosas con un recuadro")
    }

    /// Seleccionando texto, el ratón ha salido de él: desde la línea donde se pulsó hasta lo que haya a su altura,
    /// todo elegido como bloques.
    func sweep(from start: PagePieces.Key, in window: NSWindow, _ space: PageSpace) {
        let all = pieceSpots(space, pageViews(in: window))
        guard all.contains(where: { $0.key == start }) else { return }
        dropCaret()
        space.follow(window) { p in
            let keys = Set(PagePieces.sweep(all, from: start, to: p.y))
            if keys != pick.keys { pick.set(keys, anchor: start) }
        }
        Journal.log("Página: elige \(pick.count) cosas arrastrando desde un texto")
    }

    /// Lo elegido se coge de cualquier parte (no solo de su flecha) y se lleva: una raya verde dice dónde caerá.
    private func carryPicked(in window: NSWindow, _ space: PageSpace, _ views: [MarkdownTextView]) {
        let all = pieceSpots(space, views)
        guard !all.isEmpty, let first = views.first else { return }
        let column = space.rect(window: first.convert(first.bounds, to: nil))
        let left = column.minX + MarkdownTextView.gutter - 6
        let width = max(40, column.width - MarkdownTextView.gutter * 2 + 12)
        let mark = SweepMark()
        mark.line = true
        space.scroll.addSubview(mark)
        defer { mark.removeFromSuperview() }
        var target: PagePieces.Key?
        var placed = false
        Journal.log("Página: empieza a llevar \(pick.count) cosas elegidas")
        NSCursor.closedHand.set()
        space.follow(window) { p in
            let spot = PagePieces.drop(all, picked: pick.keys, at: p.y)
            target = spot.before
            placed = true
            mark.frame = space.shown(CGRect(x: left, y: spot.line - 2, width: width, height: 4))
        }
        NSCursor.arrow.set()
        guard placed else { return }
        movePicked(before: target)
    }
}

/// Un menú que se abre donde está el ratón, para los sitios donde un botón de menú estorbaría (las asas).