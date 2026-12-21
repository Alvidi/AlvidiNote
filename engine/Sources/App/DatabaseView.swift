import SwiftUI
import AppKit

// MARK: - Editor de un valor (celda o propiedad de fila)

struct PropertyEditor: View {
    let def: PropDef
    let value: PropValue?
    var compact = false
    /// En tablas de gastos, la casilla «Activo» se ve como un botón Activo / Inactivo.
    var activeToggle = false
    /// En una celda de tabla, el editor se crea al pulsar la celda: sale ya abierto (la lista, el calendario o el
    /// campo para escribir) y avisa con `onDone` al cerrarse, para volver a la celda ligera (`CellPreview`).
    var startOpen = false
    var onDone: (() -> Void)? = nil
    let onChange: (PropValue?) -> Void
    /// Para cambiar las etiquetas mismas (color, nombre, quitar una): opciones nuevas, renombrada (de, a) y quitada.
    var onOptions: (([SelectOption], (String, String)?, String?) -> Void)? = nil
    @State private var showOptions = false

    func optionsEditor(_ edit: @escaping ([SelectOption], (String, String)?, String?) -> Void) -> PropertyEditor {
        var copy = self
        copy.onOptions = edit
        return copy
    }

    var body: some View {
        switch def.type {
        case .checkbox where activeToggle:
            let on = value?.isTrue ?? false
            Button { onChange(.bool(!on)) } label: {
                OptionChip(name: on ? "Activo" : "Inactivo", color: on ? "green" : "gray")
            }
            .buttonStyle(.plain)
            .help(on ? "Cuenta en el total. Pulsa para desactivarlo." : "No cuenta en el total. Pulsa para activarlo.")
        case .checkbox:
            // Dibujada a mano: una casilla del sistema por celda pesa mucho al abrir tablas largas.
            let on = value?.isTrue ?? false
            Button { onChange(.bool(!on)) } label: {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(on ? AnyShapeStyle(Theme.green) : AnyShapeStyle(.secondary))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .date:
            DateCell(value: value, onChange: onChange, startOpen: startOpen, onDone: onDone)
        case .select, .multiSelect:
            Button { showOptions = true } label: {
                HStack(spacing: 4) {
                    let names = value?.strings ?? []
                    if names.isEmpty {
                        Text("Vacío").foregroundStyle(.tertiary)
                    } else {
                        ForEach(names, id: \.self) { n in
                            OptionChip(name: n, color: def.options?.first { $0.name == n }?.color ?? "gray")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onAppear { if startOpen { DispatchQueue.main.async { showOptions = true } } }
            .onChange(of: showOptions) { _, open in if !open { onDone?() } }
            .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                OptionPicker(def: def, selected: value?.strings ?? [], onOptions: onOptions) { names in
                    if def.type == .select {
                        onChange(names.last.map { .text($0) })
                        showOptions = false
                    } else {
                        onChange(names.isEmpty ? nil : .list(names))
                    }
                }
            }
        case .number:
            CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "Vacío", startEditing: startOpen, onDone: onDone) { t in
                let n = Double(t.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
                onChange(n.map { .number($0) })
            }
            .monospacedDigit()
        case .url:
            HStack(spacing: 4) {
                CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "https://", startEditing: startOpen, onDone: onDone) { t in onChange(t.isEmpty ? nil : .text(t)) }
                if let s = value?.display, let url = URL(string: s), url.scheme != nil {
                    Button { LinkStore.openWeb(url) } label: { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.borderless)
                        .help("Abrir enlace")
                }
            }
        default:
            CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "Vacío", startEditing: startOpen, onDone: onDone) { t in onChange(t.isEmpty ? nil : .text(t)) }
        }
    }
}

/// Lo que se ve en una celda de tabla mientras no se edita: solo texto y etiquetas, sin botones, campos ni ventanitas.
/// Una tabla larga tiene cientos de celdas y cada control pesaba al abrirla. El editor de verdad (`PropertyEditor`)
/// se crea al pulsar la celda, ya abierto.
struct CellPreview: View {
    let def: PropDef
    let value: PropValue?
    var activeToggle = false

    var body: some View {
        switch def.type {
        case .checkbox where activeToggle:
            let on = value?.isTrue ?? false
            OptionChip(name: on ? "Activo" : "Inactivo", color: on ? "green" : "gray")
                .help(on ? "Cuenta en el total. Pulsa para desactivarlo." : "No cuenta en el total. Pulsa para activarlo.")
        case .checkbox:
            let on = value?.isTrue ?? false
            Image(systemName: on ? "checkmark.square.fill" : "square")
                .font(.system(size: 15))
                .foregroundStyle(on ? AnyShapeStyle(Theme.green) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
        case .date:
            Group {
                if let date = value.flatMap({ DateCell.fmt.date(from: $0.display) }) { Text(DateCell.pretty.string(from: date)) }
                else { Text("Vacío").foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .select, .multiSelect:
            HStack(spacing: 4) {
                let names = value?.strings ?? []
                if names.isEmpty {
                    Text("Vacío").foregroundStyle(.tertiary)
                } else {
                    ForEach(names, id: \.self) { n in
                        OptionChip(name: n, color: def.options?.first { $0.name == n }?.color ?? "gray")
                    }
                }
                Spacer(minLength: 0)
            }
        case .url:
            HStack(spacing: 4) {
                Text(value?.display ?? " ").lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let s = value?.display, let url = URL(string: s), url.scheme != nil {
                    Button { LinkStore.openWeb(url) } label: { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.green)
                        .help("Abrir enlace")
                }
            }
        case .number:
            Text(value?.display ?? " ").lineLimit(1).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            Text(value?.display ?? " ").lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Campo de texto que guarda al pulsar Intro o al salir del campo.
///
/// Mientras no se escribe en él es un texto normal: el campo de verdad solo existe en la celda que se está
/// editando. Una tabla con cientos de campos de texto a la vez tarda segundos en abrirse.
struct CommitField: View {
    let initial: String
    var placeholder = ""
    var bold = false
    /// Empieza ya escribiendo (una celda de tabla recién pulsada) y avisa con `onDone` al terminar.
    var startEditing = false
    var onDone: (() -> Void)? = nil
    let onCommit: (String) -> Void
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        field
            .onAppear { if startEditing && !editing { text = initial; editing = true } }
            .onChange(of: editing) { _, now in if !now { onDone?() } }
    }

    @ViewBuilder
    private var field: some View {
        if editing {
            // El tamaño lo da un texto invisible con lo escrito: así el campo no baila al teclear cuando va
            // ajustado a su contenido (el título de un cubo).
            Text((text.isEmpty ? (placeholder.isEmpty ? " " : placeholder) : text) + "  ")
                .fontWeight(bold ? .medium : .regular)
                .lineLimit(1)
                .hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .fontWeight(bold ? .medium : .regular)
                .focused($focused)
                .onAppear {
                    DispatchQueue.main.async {
                        focused = true
                        // El cursor al final, sin seleccionar todo: así un clic no deja el texto a punto de borrarse.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
                        }
                    }
                }
                .onSubmit { commit(); editing = false }
                .onChange(of: focused) { if !focused { commit(); editing = false } }
                }
        } else {
            Text(initial.isEmpty ? (placeholder.isEmpty ? " " : placeholder) : initial)
                .fontWeight(bold ? .medium : .regular)
                .foregroundStyle(initial.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { text = initial; editing = true }
        }
    }

    private func commit() {
        if text != initial { onCommit(text) }
    }
}

struct DateCell: View {
    let value: PropValue?
    let onChange: (PropValue?) -> Void
    var startOpen = false
    var onDone: (() -> Void)? = nil
    @State private var open = false
    @State private var picked = Date()
    static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    static let pretty: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    var body: some View {
        let date = value.flatMap { Self.fmt.date(from: $0.display) }
        Button {
            picked = date ?? Date()
            open = true
        } label: {
            Group {
                if let date { Text(Self.pretty.string(from: date)) } else { Text("Vacío").foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear {
            if startOpen {
                picked = value.flatMap { Self.fmt.date(from: $0.display) } ?? Date()
                DispatchQueue.main.async { open = true }
            }
        }
        .onChange(of: open) { _, now in if !now { onDone?() } }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                DatePicker("", selection: $picked, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    Button("Hoy") { picked = Date() }
                    Spacer()
                    if date != nil { Button("Quitar", role: .destructive) { onChange(nil); open = false } }
                    Button("Listo") { onChange(.text(Self.fmt.string(from: picked))); open = false }
                        .buttonStyle(.borderedProminent).tint(Theme.green)
                }
            }
            .padding(12)
            .frame(width: 260)
        }
    }
}

struct OptionPicker: View {
    let def: PropDef
    @State var selected: [String]
    /// Si viene, cada etiqueta lleva su menú para cambiarle el color o el nombre, o quitarla.
    var onOptions: (([SelectOption], (String, String)?, String?) -> Void)? = nil
    let onChange: ([String]) -> Void
    @State private var query = ""
    @State private var all: [SelectOption]
    @State private var renaming: String?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    init(def: PropDef, selected: [String], onOptions: (([SelectOption], (String, String)?, String?) -> Void)? = nil, onChange: @escaping ([String]) -> Void) {
        self.def = def
        self._selected = State(initialValue: selected)
        self._all = State(initialValue: def.options ?? [])
        self.onOptions = onOptions
        self.onChange = onChange
    }

    var body: some View {
        let options = all.filter { query.isEmpty || norm($0.name).contains(norm(query)) }
        let exact = all.contains { norm($0.name) == norm(query.trimmingCharacters(in: .whitespaces)) }
        VStack(alignment: .leading, spacing: 4) {
            TextField("Busca o crea una opción", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let q = query.trimmingCharacters(in: .whitespaces)
                    guard !q.isEmpty else { return }
                    toggle(all.first { norm($0.name) == norm(q) }?.name ?? q)
                    query = ""
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(options, id: \.name) { o in
                        if renaming == o.name {
                            TextField("Nombre", text: $newName)
                                .textFieldStyle(.roundedBorder)
                                .focused($nameFocused)
                                .onSubmit { commitName(o) }
                                .onExitCommand { renaming = nil }
                                .onAppear { nameFocused = true }
                        } else {
                            HStack(spacing: 2) {
                                Button { toggle(o.name) } label: {
                                    HStack {
                                        OptionChip(name: o.name, color: o.color)
                                        Spacer()
                                        if selected.contains(o.name) { Image(systemName: "checkmark").foregroundStyle(Theme.green) }
                                    }
                                    .padding(.vertical, 3).padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if onOptions != nil {
                                    Menu {
                                        Section("Color") {
                                            ForEach(PageTint.names, id: \.0) { name, label in
                                                Button { recolor(o, name) } label: {
                                                    if o.color == name { Label(label, systemImage: "checkmark") } else { Text(label) }
                                                }
                                            }
                                        }
                                        Divider()
                                        Button("Cambiar el nombre") { newName = o.name; renaming = o.name }
                                        Button("Quitar esta etiqueta", role: .destructive) { remove(o) }
                                    } label: {
                                        Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 22, height: 20).contentShape(Rectangle())
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                    .help("Color, nombre o quitar")
                                }
                            }
                        }
                    }
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty && !exact {
                        Button { toggle(query.trimmingCharacters(in: .whitespaces)); query = "" } label: {
                            Label("Crear «\(query.trimmingCharacters(in: .whitespaces))»", systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                        .padding(.top, 4)
                    }
                    if options.isEmpty && query.isEmpty {
                        Text("Escribe para crear la primera opción.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(10)
        .frame(width: 250)
    }

    private func toggle(_ name: String) {
        if !all.contains(where: { $0.name == name }) { all.append(SelectOption(name: name, color: nextColor(all.map(\.color)))) }
        if def.type == .select { selected = [name] }
        else if let i = selected.firstIndex(of: name) { selected.remove(at: i) }
        else { selected.append(name) }
        onChange(selected)
    }

    private func recolor(_ option: SelectOption, _ color: String) {
        all = all.map { $0.name == option.name ? SelectOption(name: $0.name, color: color) : $0 }
        onOptions?(all, nil, nil)
    }

    private func commitName(_ option: SelectOption) {
        let fresh = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !fresh.isEmpty, fresh != option.name, !all.contains(where: { $0.name == fresh }) else { return }
        all = all.map { $0.name == option.name ? SelectOption(name: fresh, color: $0.color) : $0 }
        selected = selected.map { $0 == option.name ? fresh : $0 }
        onOptions?(all, (option.name, fresh), nil)
    }

    /// Quita la etiqueta de la lista y de las filas que la llevaban (las filas no se pierden).
    private func remove(_ option: SelectOption) {
        all.removeAll { $0.name == option.name }
        selected.removeAll { $0 == option.name }
        onOptions?(all, nil, option.name)
    }
}

// MARK: - Base de datos

/// Recuerda qué tarjetas del tablero llevan contenido, para no leerlas del disco en cada redibujado.
final class CardMarkCache {
    var items: [String: (stamp: String, mark: String?)] = [:]
}

struct DatabaseView: View {
    @ObservedObject var doc: PageDoc
    var compact = false
    @EnvironmentObject var model: AppModel
    @State private var liveWidths: [String: CGFloat] = [:]
    @State private var dragStart: [String: CGFloat] = [:]
    private let gridLine = Color.primary.opacity(0.09)
    @State private var filter = ""
    /// El filtro cuya cajita está abierta (el id de su propiedad).
    @State private var openFilter: String?
    @State private var renaming: PropDef?
    /// Tablero: el nombre de la columna que se está creando (nil = no se está creando ninguna).
    @State private var newColumn: String?
    @State private var markCache = CardMarkCache()
    /// Tablero: la columna que se está arrastrando y cuántos huecos lleva recorridos.
    @State private var columnDrag: (key: String, steps: Int)?

    /// Cuánto se aparta una columna para dejarle el hueco a la que se arrastra.
    private func columnShift(_ key: String, _ names: [String]) -> CGFloat {
        guard let drag = columnDrag, key != drag.key, let from = names.firstIndex(of: drag.key), let i = names.firstIndex(of: key) else { return 0 }
        let to = min(max(from + drag.steps, 0), names.count - 1)
        if from < to, i > from, i <= to { return -272 }
        if to < from, i >= to, i < from { return 272 }
        return 0
    }

    /// Las «Tareas» son siempre un tablero: no enseñan la opción de verlas como tabla.
    private var isTasks: Bool { schema.contains { $0.id == "tarea" && $0.type == .title } }
    private var showsBoard: Bool { isTasks || view.kind == "board" }
    @State private var newName = ""

    private var schema: [PropDef] { doc.page?.meta.schema ?? [] }
    private var view: DbView { doc.page?.meta.view ?? DbView(kind: "table") }

    /// El orden y los filtros guardados en la base (DbRules.swift), sin los de propiedades que ya no existen.
    private var sort: DbSort? { view.sort.flatMap { s in schema.contains { $0.id == s.prop } ? s : nil } }
    private var rules: [DbFilter] { DbRules.filters(view).filter { f in schema.contains { $0.id == f.prop } } }

    private var visibleRows: [PageMeta] {
        var rows = doc.rows.filter { !$0.archived }
        let q = norm(filter.trimmingCharacters(in: .whitespaces))
        if !q.isEmpty {
            rows = rows.filter { norm($0.title + " " + ($0.props?.values.map(\.display).joined(separator: " ") ?? "")).contains(q) }
        }
        return DbRules.apply(rows, view: view, schema: schema)
    }

    /// La selección por la que está agrupada la tabla, si la hay.
    private var tableGroupDef: PropDef? {
        guard let id = view.tableGroup else { return nil }
        return schema.first { $0.id == id && ($0.type == .select || $0.type == .multiSelect) }
    }

    private func setTableGroup(_ prop: String?) {
        var v = view
        v.tableGroup = prop
        doc.setView(v)
    }

    /// Guarda el orden: por una propiedad, o ninguno (nil). Se queda al salir y volver, como en Notion.
    private func setSort(_ prop: String?, descending: Bool = false) {
        var v = view
        v.sort = prop.map { DbSort(prop: $0, descending: descending) }
        doc.setView(v)
    }

    /// Pone, cambia o (con nil) quita el filtro de una propiedad. Uno por propiedad, como en Notion.
    private func setRule(_ prop: String, _ rule: DbFilter?) {
        var v = view
        var list = DbRules.filters(v)
        if let i = list.firstIndex(where: { $0.prop == prop }) {
            if let rule { list[i] = rule } else { list.remove(at: i) }
        } else if let rule {
            list.append(rule)
        } else {
            return
        }
        if rule == nil, openFilter == prop { openFilter = nil }
        v.filter = list.isEmpty ? nil : list
        v.filters = nil
        doc.setView(v)
    }

    private func clearFilters() {
        openFilter = nil
        var v = view
        v.filter = nil
        v.filters = nil
        doc.setView(v)
    }

    /// Filtrar por una opción desde la cabecera: se pone o se quita; vale cualquiera de las marcadas.
    private func toggleOption(_ def: PropDef, _ name: String) {
        let current = rules.first { $0.prop == def.id }
        var values = current?.op == FilterOp.is.rawValue ? (current?.values ?? []) : []
        if let i = values.firstIndex(of: name) { values.remove(at: i) } else { values.append(name) }
        setRule(def.id, values.isEmpty ? nil : DbFilter(prop: def.id, op: FilterOp.is.rawValue, values: values))
    }

    /// «Filtrar…»: pone el filtro (si no lo tiene) y abre su cajita para elegir cómo y con qué.
    private func startFilter(_ def: PropDef) {
        if !rules.contains(where: { $0.prop == def.id }) { setRule(def.id, DbRules.starter(for: def)) }
        // Un momento después, cuando el menú ya se ha cerrado y la pastilla del filtro ya está puesta.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { openFilter = def.id }
    }

    /// Encima de la tabla, solo si hay orden o filtros: qué se está viendo, como en Notion. El orden se cambia en su
    /// menú; cada filtro se cambia pulsándolo y se quita con su ✕.
    @ViewBuilder
    private var filterBar: some View {
        let active = rules
        if sort != nil || !active.isEmpty {
            HStack(spacing: 6) {
                if let s = sort, let def = schema.first(where: { $0.id == s.prop }) {
                    let labels = DbRules.sortLabels(def.type)
                    Menu {
                        Button("Ordenar " + labels.up + (s.descending ? "" : "  ✓")) { setSort(def.id) }
                        Button("Ordenar " + labels.down + (s.descending ? "  ✓" : "")) { setSort(def.id, descending: true) }
                        Divider()
                        Button("Quitar orden") { setSort(nil) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: s.descending ? "arrow.up" : "arrow.down").font(.caption)
                            Text(def.name).lineLimit(1)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.green.opacity(0.12)))
                    .help("Ordenada por «\(def.name)», " + (s.descending ? labels.down : labels.up))
                }
                ForEach(active, id: \.prop) { f in
                    if let def = schema.first(where: { $0.id == f.prop }) {
                        FilterChip(def: def, rule: f,
                                   open: Binding(get: { openFilter == f.prop }, set: { openFilter = $0 ? f.prop : nil }),
                                   onChange: { setRule(def.id, $0) })
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
        }
    }

    /// «Filtrar» en el menú de una columna. Selección, etiquetas y casillas llevan sus opciones a mano; lo demás abre la
    /// cajita del filtro para escribir con qué.
    private func filterItems(_ def: PropDef) -> [PopMenu.Item?] {
        let current = rules.first { $0.prop == def.id }
        switch def.type {
        case .select, .multiSelect:
            let chosen = current?.op == FilterOp.is.rawValue ? (current?.values ?? []) : []
            var kids = (def.options ?? []).map { option in
                PopMenu.Item(title: option.name + (chosen.contains(option.name) ? "  ✓" : ""), symbol: "", action: { toggleOption(def, option.name) })
            }
            let none = current?.op == FilterOp.empty.rawValue
            kids.append(.init(title: "Sin \(def.name.lowercased())" + (none ? "  ✓" : ""), symbol: "", action: {
                setRule(def.id, none ? nil : DbFilter(prop: def.id, op: FilterOp.empty.rawValue))
            }))
            kids.append(.init(title: "Más opciones…", symbol: "slider.horizontal.3", action: { startFilter(def) }))
            if current != nil { kids.append(.init(title: "Quitar este filtro", symbol: "xmark", action: { setRule(def.id, nil) })) }
            return [.init(title: "Filtrar", symbol: "line.3.horizontal.decrease.circle", action: {}, children: kids)]
        case .checkbox:
            var kids: [PopMenu.Item] = [
                .init(title: "Marcadas" + (current?.op == FilterOp.checked.rawValue ? "  ✓" : ""), symbol: "checkmark.square", action: {
                    setRule(def.id, DbFilter(prop: def.id, op: FilterOp.checked.rawValue))
                }),
                .init(title: "Sin marcar" + (current?.op == FilterOp.unchecked.rawValue ? "  ✓" : ""), symbol: "square", action: {
                    setRule(def.id, DbFilter(prop: def.id, op: FilterOp.unchecked.rawValue))
                }),
            ]
            if current != nil { kids.append(.init(title: "Quitar este filtro", symbol: "xmark", action: { setRule(def.id, nil) })) }
            return [.init(title: "Filtrar", symbol: "line.3.horizontal.decrease.circle", action: {}, children: kids)]
        default:
            var out: [PopMenu.Item?] = [.init(title: current == nil ? "Filtrar…" : "Cambiar el filtro…", symbol: "line.3.horizontal.decrease.circle", action: { startFilter(def) })]
            if current != nil { out.append(.init(title: "Quitar el filtro", symbol: "xmark", action: { setRule(def.id, nil) })) }
            return out
        }
    }

    /// Las filas repartidas por apartados, en el orden de las opciones; al final, las que no tienen ninguna.
    private func grouped(_ rows: [PageMeta], by def: PropDef) -> [(key: String, color: String, rows: [PageMeta])] {
        var buckets: [String: [PageMeta]] = [:]
        for row in rows {
            let key = row.props?[def.id]?.strings.first { !$0.isEmpty } ?? ""
            buckets[key, default: []].append(row)
        }
        var out: [(key: String, color: String, rows: [PageMeta])] = []
        for option in def.options ?? [] {
            if let list = buckets.removeValue(forKey: option.name) { out.append((option.name, option.color, list)) }
        }
        for (key, list) in buckets.sorted(by: { $0.key < $1.key }) where !key.isEmpty { out.append((key, "gray", list)) }
        if let none = buckets[""] { out.append(("", "gray", none)) }
        return out
    }

    private func connectCalendar(_ prop: String?) {
        var v = view
        v.calendar = prop
        doc.setView(v)
        model.refresh()
    }

    /// «Conectar al calendario»: las filas con fecha salen en el Calendario de la app, cada una en su día.
    @ViewBuilder
    private var calendarLink: some View {
        let dates = schema.filter { $0.type == .date }
        let current = dates.first { $0.id == view.calendar }
        if let current {
            Button { connectCalendar(nil) } label: { Label("En el calendario", systemImage: "calendar.badge.checkmark") }
                .controlSize(compact ? .small : .regular)
                .tint(Theme.green)
                .help("Las filas con «\(current.name)» salen en el Calendario. Pulsa para quitarlas de allí.")
        } else if dates.count == 1, let only = dates.first {
            Button { connectCalendar(only.id) } label: { Label("Conectar al calendario", systemImage: "calendar.badge.plus") }
                .controlSize(compact ? .small : .regular)
                .help("Las filas con «\(only.name)» saldrán en el Calendario de AlvidiNote, cada una en su día")
        } else if dates.count > 1 {
            Menu {
                ForEach(dates) { d in Button(d.name) { connectCalendar(d.id) } }
            } label: { Label("Conectar al calendario", systemImage: "calendar.badge.plus") }
            .controlSize(compact ? .small : .regular)
            .fixedSize()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                if !isTasks {
                    // Solo se nombra la vista que se está viendo; la otra queda dentro del menú, para no
                    // tener a la vista una pestaña que no se usa.
                    Menu {
                        Button("Ver como tabla" + (view.kind == "board" ? "" : "  ✓")) { var v = view; v.kind = "table"; doc.setView(v) }
                        Button("Ver como tablero" + (view.kind == "board" ? "  ✓" : "")) { var v = view; v.kind = "board"; doc.setView(v) }
                    } label: {
                        Label(view.kind == "board" ? "Tablero" : "Tabla", systemImage: view.kind == "board" ? "rectangle.split.3x1" : "tablecells")
                            .font(.callout.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Cambiar entre tabla y tablero")
                }
                if showsBoard {
                    let selects = schema.filter { $0.type == .select }
                    if selects.count > 1 {
                        Picker("Agrupar por", selection: Binding(get: { groupDef?.id ?? "" }, set: { var v = view; v.groupBy = $0; doc.setView(v) })) {
                            ForEach(selects) { Text($0.name).tag($0.id) }
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .padding(.leading, 8)
                    }
                }
                Spacer()
                calendarLink
                // Siempre a la vista, aunque el tablero no quepa entero: crear otra columna.
                if showsBoard, groupDef != nil {
                    Button { newColumn = "" } label: { Label("Columna", systemImage: "plus") }
                        .controlSize(compact ? .small : .regular)
                        .help("Añadir una columna al tablero, por ejemplo «Bloqueado»")
                }
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Buscar", text: $filter)
                        .textFieldStyle(.plain)
                        .frame(width: 130)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                Button { addRow() } label: { Label("Nuevo", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.green)
                    .controlSize(compact ? .small : .regular)
            }
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) { Rectangle().fill(gridLine).frame(height: 1) }

            filterBar

            if showsBoard {
                board
            } else {
                table
                if let cfg = view.budget { BudgetSummary(rows: visibleRows, cfg: cfg) }
            }
        }
        .alert("Nueva columna", isPresented: Binding(get: { newColumn != nil }, set: { if !$0 { newColumn = nil } })) {
            TextField("Nombre, por ejemplo Bloqueado", text: Binding(get: { newColumn ?? "" }, set: { newColumn = $0 }))
            Button("Añadir") { if let g = groupDef { commitColumn(g) } }
            Button("Cancelar", role: .cancel) { newColumn = nil }
        }
        .alert("Renombrar propiedad", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $newName)
            Button("Guardar") {
                if let r = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    doc.updateSchema(schema.map { $0.id == r.id ? PropDef(id: $0.id, name: newName, type: $0.type, options: $0.options) : $0 })
                }
                renaming = nil
            }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
    }

    private func addRow(_ props: [String: PropValue]? = nil) {
        var p = props ?? [:]
        // En una tabla de gastos, lo nuevo empieza activo para que cuente en el total.
        if let active = view.budget?.active, p[active] == nil { p[active] = .bool(true) }
        _ = doc.addRow(props: p.isEmpty ? nil : p)
    }

    private func width(_ def: PropDef) -> CGFloat {
        if let w = liveWidths[def.id] { return w }
        if let w = view.widths?[def.id] { return CGFloat(w) }
        switch def.type {
        case .title: return 260
        case .checkbox: return 100
        case .number: return 120
        case .date: return 170
        default: return 180
        }
    }

    /// Borde derecho de la cabecera: arrastrar cambia el ancho de la columna (como en Notion).
    private func resizer(_ def: PropDef) -> some View {
        Rectangle().fill(gridLine).frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { v in
                            if dragStart[def.id] == nil { dragStart[def.id] = width(def) }
                            liveWidths[def.id] = max(80, (dragStart[def.id] ?? 160) + v.translation.width)
                        }
                        .onEnded { _ in
                            if let w = liveWidths[def.id] {
                                var v = view
                                var ws = v.widths ?? [:]
                                ws[def.id] = Double(w.rounded())
                                v.widths = ws
                                doc.setView(v)
                            }
                            liveWidths[def.id] = nil
                            dragStart[def.id] = nil
                        })
            }
    }

    // MARK: Tabla

    private var table: some View {
        // Filtrar, ordenar y medir se hace una vez por pintado, no una vez por fila.
        let rows = visibleRows
        let widths = Dictionary(uniqueKeysWithValues: schema.map { ($0.id, width($0)) })
        // Dónde acaba cada columna, para sus rayas.
        var edges: [CGFloat] = []
        var x: CGFloat = 0
        for def in schema { x += widths[def.id] ?? 180; edges.append(x) }
        if view.budget != nil { x += 120; edges.append(x) }
        return HScroll {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(schema) { def in
                        header(def)
                            .frame(width: width(def), height: 34, alignment: .leading)
                            .overlay(alignment: .trailing) { resizer(def) }
                    }
                    if view.budget != nil {
                        HStack(spacing: 5) {
                            Image(systemName: "function").foregroundStyle(.tertiary)
                            Text("Al año")
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(width: 120, height: 34, alignment: .leading)
                        .overlay(alignment: .trailing) { Rectangle().fill(gridLine).frame(width: 1) }
                        .help("Precio × veces al año. Se calcula solo.")
                    }
                    // Como las cabeceras: un menú normal de macOS que se crea al pulsar.
                    HoverTap(action: {
                        PopMenu.show(PropType.allCases.filter { $0 != .title }.map { t in
                            PopMenu.Item(title: t.label, symbol: t.symbol, action: { addProperty(t) })
                        })
                    }) {
                        Image(systemName: "plus").foregroundStyle(.secondary).frame(width: 44, height: 34)
                    }
                    .help("Añadir propiedad")
                }
                .overlay(alignment: .bottom) { Rectangle().fill(gridLine).frame(height: 1) }

                if let group = tableGroupDef {
                    // Agrupada: un apartado por opción, con su etiqueta y cuántas filas tiene.
                    ForEach(grouped(rows, by: group), id: \.key) { part in
                        HStack(spacing: 8) {
                            OptionChip(name: part.key.isEmpty ? "Sin \(group.name.lowercased())" : part.key, color: part.color)
                            Text("\(part.rows.count)").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8).padding(.top, 10)
                        .frame(height: 38, alignment: .leading)
                        .overlay(alignment: .bottom) { Rectangle().fill(gridLine).frame(height: 1) }
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(part.rows) { row in
                                DbTableRow(row: row, schema: schema, widths: widths,
                                           budget: view.budget, doc: doc, onOpen: { model.route = .page(row.id) })
                            }
                        }
                        .overlay { ColumnLines(edges: edges, color: gridLine) }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            DbTableRow(row: row, schema: schema, widths: widths,
                                       budget: view.budget, doc: doc, onOpen: { model.route = .page(row.id) })
                        }
                    }
                    .overlay { ColumnLines(edges: edges, color: gridLine) }
                }

                Button { addRow() } label: {
                    Label("Nuevo", systemImage: "plus").foregroundStyle(.secondary).padding(.horizontal, 8)
                        .frame(height: 32)
                }
                .buttonStyle(.borderless)
                .overlay(alignment: .bottom) { Rectangle().fill(gridLine).frame(height: 1) }

                HStack(spacing: 4) {
                    Text("Recuento").foregroundStyle(.tertiary)
                    Text("\(rows.count)").foregroundStyle(.secondary)
                    if !rules.isEmpty {
                        Text("· con filtro").foregroundStyle(Theme.green)
                        Button("Quitar filtros") { clearFilters() }.buttonStyle(.borderless)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 8).padding(.top, 6)


                if doc.rows.isEmpty {
                    Text("Cada fila es también una página: ábrela para escribir dentro.")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 4)
                }
            }
            .padding(.bottom, 6)
        }
    }

    /// La cabecera de una columna. Su menú es un menú normal de macOS que se crea al pulsar: un desplegable del sistema
    /// por columna (Menu de SwiftUI) metía un control de AppKit por cabecera, y cada uno hace recolocar la ventana
    /// entera al abrir la tabla.
    private func header(_ def: PropDef) -> some View {
        HStack(spacing: 5) {
            Image(systemName: def.type.symbol).foregroundStyle(.tertiary)
            Text(def.name).lineLimit(1)
            if let s = sort, s.prop == def.id { Image(systemName: s.descending ? "arrow.up" : "arrow.down").foregroundStyle(Theme.green) }
            if rules.contains(where: { $0.prop == def.id }) { Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Theme.green) }
            if view.tableGroup == def.id { Image(systemName: "rectangle.grid.1x2").foregroundStyle(Theme.green) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { PopMenu.show(headerItems(def)) }
    }

    private func headerItems(_ def: PropDef) -> [PopMenu.Item?] {
        var items: [PopMenu.Item?] = []
        items.append(.init(title: "Renombrar…", symbol: "pencil", action: { newName = def.name; renaming = def }))
        items.append(nil)
        let labels = DbRules.sortLabels(def.type)
        let sorted = sort?.prop == def.id ? sort : nil
        items.append(.init(title: "Ordenar " + labels.up + (sorted?.descending == false ? "  ✓" : ""), symbol: "arrow.down", action: { setSort(def.id) }))
        items.append(.init(title: "Ordenar " + labels.down + (sorted?.descending == true ? "  ✓" : ""), symbol: "arrow.up", action: { setSort(def.id, descending: true) }))
        if sorted != nil { items.append(.init(title: "Quitar orden", symbol: "xmark", action: { setSort(nil) })) }
        items.append(contentsOf: filterItems(def))
        if def.type == .select || def.type == .multiSelect {
            items.append(nil)
            if view.tableGroup == def.id {
                items.append(.init(title: "Quitar la agrupación", symbol: "rectangle.grid.1x2", action: { setTableGroup(nil) }))
            } else {
                items.append(.init(title: "Agrupar por «\(def.name)»", symbol: "rectangle.grid.1x2", action: { setTableGroup(def.id) }))
            }
        }
        if def.type == .date {
            items.append(nil)
            if doc.page?.meta.view?.calendar == def.id {
                items.append(.init(title: "Quitar del calendario", symbol: "calendar.badge.minus", action: { connectCalendar(nil) }))
            } else {
                items.append(.init(title: "Conectar al calendario", symbol: "calendar.badge.plus", action: { connectCalendar(def.id) }))
            }
        }
        if def.type != .title {
            let types = PropType.allCases.filter { $0 != .title }.map { t in
                PopMenu.Item(title: t.label + (t == def.type ? "  ✓" : ""), symbol: t.symbol, action: { changeType(def, t) })
            }
            items.append(.init(title: "Tipo", symbol: "textformat", action: {}, children: types))
            items.append(nil)
            items.append(.init(title: "Eliminar propiedad", symbol: "trash", action: { doc.updateSchema(schema.filter { $0.id != def.id }) }))
        }
        return items
    }

    private func addProperty(_ t: PropType) {
        var s = schema
        s.append(PropDef(id: uniquePropId(s, t.label), name: t.label, type: t, options: t == .select || t == .multiSelect ? [] : nil))
        doc.updateSchema(s)
    }

    private func changeType(_ def: PropDef, _ t: PropType) {
        doc.updateSchema(schema.map { $0.id == def.id ? PropDef(id: $0.id, name: $0.name, type: t, options: (t == .select || t == .multiSelect) ? ($0.options ?? []) : $0.options) : $0 })
    }

    // MARK: Tablero

    private var groupDef: PropDef? {
        let selects = schema.filter { $0.type == .select }
        return selects.first { $0.id == view.groupBy } ?? selects.first
    }

    /// Qué tarjetas llevan algo escrito dentro, y si hay imágenes: en el tablero solo se ve el nombre.
    private func cardMarks(_ rows: [PageMeta]) -> [String: String] {
        guard let store = doc.store else { return [:] }
        var out: [String: String] = [:]
        for row in rows {
            // Cada tarjeta se lee del disco una sola vez, y otra solo si ha cambiado: el tablero se redibuja mucho.
            if let seen = markCache.items[row.id], seen.stamp == row.updated { out[row.id] = seen.mark; continue }
            let text = (try? store.get(row.id))?.content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mark: String? = text.isEmpty ? nil : (text.contains("![") ? "photo" : "text.alignleft")
            markCache.items[row.id] = (row.updated, mark)
            out[row.id] = mark
        }
        return out
    }

    @ViewBuilder
    private var board: some View {
        if let g = groupDef {
            let columns: [BoardCol] = (g.options ?? []).map { BoardCol(key: $0.name, color: $0.color) } + [BoardCol(key: "", color: "gray")]
            // Las tarjetas se reparten por columnas de una pasada, en vez de filtrar toda la lista por cada columna.
            let grouped = Dictionary(grouping: visibleRows) { $0.props?[g.id]?.display ?? "" }
            let marks = cardMarks(visibleRows)
            let names = (g.options ?? []).map(\.name)
            HScroll {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(columns, id: \.key) { col in
                        let items = grouped[col.key] ?? []
                        if !(col.key.isEmpty && items.isEmpty && !(g.options ?? []).isEmpty) {
                            BoardColumn(title: col.key.isEmpty ? "Sin \(g.name.lowercased())" : col.key, color: col.color, rows: items, schema: schema, group: g,
                                        onOpen: { model.route = .page($0) },
                                        onDrop: { id in doc.setValue(row: id, def: g, value: col.key.isEmpty ? nil : .text(col.key)) },
                                        onAdd: { doc.addRow(props: col.key.isEmpty ? nil : [g.id: .text(col.key)]) },
                                        onRename: { id, text in
                                            if let title = schema.first(where: { $0.type == .title }) { doc.setValue(row: id, def: title, value: .text(text)) }
                                        },
                                        onDelete: { doc.archiveRow($0) },
                                        onRemoveColumn: col.key.isEmpty ? nil : { removeColumn(col.key, from: g) },
                                        onRenameColumn: col.key.isEmpty ? nil : { name, color in renameColumn(col.key, to: name, color: color, in: g) },
                                        onMoveColumn: col.key.isEmpty ? nil : { step in moveColumn(col.key, by: step, in: g) },
                                        onDropColumn: col.key.isEmpty ? nil : { moved in moveColumn(moved, onto: col.key, in: g) },
                                        columnKey: col.key,
                                        onDragColumn: col.key.isEmpty ? nil : { steps in
                                            let next = steps.map { (key: col.key, steps: $0) }
                                            guard next?.key != columnDrag?.key || next?.steps != columnDrag?.steps else { return }
                                            columnDrag = next
                                        },
                                        stepsLeft: names.firstIndex(of: col.key) ?? 0,
                                        stepsRight: names.firstIndex(of: col.key).map { names.count - 1 - $0 } ?? 0,
                                        shift: columnShift(col.key, names),
                                        marks: marks)
                        }
                    }
                    addColumn(to: g)
                }
                .padding(.bottom, 8)
            }
        } else {
            VStack(spacing: 10) {
                Text("El tablero agrupa las filas por una propiedad de tipo Selección.").foregroundStyle(.secondary)
                Button("Añadir propiedad Selección") { addProperty(.select) }
            }
            .frame(maxWidth: .infinity)
            .padding(30)
            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.quaternary))
        }
    }
}

private extension DatabaseView {
    static let columnColors = ["red", "orange", "yellow", "purple", "pink", "brown", "blue", "green", "gray"]

    /// Al final del tablero: un «+» para crear otra columna (por ejemplo «Bloqueado»).
    @ViewBuilder
    func addColumn(to g: PropDef) -> some View {
        Button { newColumn = "" } label: {
            Label("Nueva columna", systemImage: "plus")
                .font(.callout).foregroundStyle(.secondary)
                .padding(10)
                .frame(width: 220, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(Color.primary.opacity(0.18)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func commitColumn(_ g: PropDef) {
        guard let raw = newColumn else { return }
        newColumn = nil
        let name = raw.trimmingCharacters(in: .whitespaces)
        var options = g.options ?? []
        guard !name.isEmpty, !options.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        let used = Set(options.map(\.color))
        let color = Self.columnColors.first { !used.contains($0) } ?? "gray"
        options.append(SelectOption(name: name, color: color))
        doc.updateSchema(schema.map { $0.id == g.id ? PropDef(id: $0.id, name: $0.name, type: $0.type, options: options) : $0 })
    }

    /// Quita la columna. Sus tarjetas no se pierden: pasan a «Sin estado».
    /// Cambia el nombre (y, si se pide, el color) de una columna del tablero: la opción y todas sus tarjetas.
    func renameColumn(_ name: String, to new: String, color: String? = nil, in g: PropDef) {
        let fresh = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fresh.isEmpty else { return }
        let taken = fresh != name && (g.options ?? []).contains { $0.name == fresh }
        guard !taken else { return }
        // Primero la opción nueva en su sitio; luego las tarjetas; así ninguna se queda sin columna.
        let options = (g.options ?? []).map { $0.name == name ? SelectOption(name: fresh, color: color ?? $0.color) : $0 }
        let updated = PropDef(id: g.id, name: g.name, type: g.type, options: options)
        doc.updateSchema(schema.map { $0.id == g.id ? updated : $0 })
        if fresh != name {
            for row in doc.rows where (row.props?[g.id]?.display ?? "") == name { doc.setValue(row: row.id, def: updated, value: .text(fresh)) }
        }
    }

    /// Cambia el orden de las columnas del tablero: un paso a la izquierda (-1) o a la derecha (+1).
    func moveColumn(_ name: String, by step: Int, in g: PropDef) {
        var options = g.options ?? []
        guard let from = options.firstIndex(where: { $0.name == name }) else { return }
        // Varios pasos de una vez (al arrastrar): se queda en el borde si se pasa.
        let to = min(max(from + step, 0), options.count - 1)
        guard to != from else { return }
        let moved = options.remove(at: from)
        options.insert(moved, at: to)
        doc.updateSchema(schema.map { $0.id == g.id ? PropDef(id: g.id, name: g.name, type: g.type, options: options) : $0 })
    }

    /// Arrastrando: la columna soltada ocupa el sitio de aquella sobre la que cae.
    func moveColumn(_ name: String, onto target: String, in g: PropDef) {
        var options = g.options ?? []
        guard name != target, let from = options.firstIndex(where: { $0.name == name }),
              let to = options.firstIndex(where: { $0.name == target }) else { return }
        let moved = options.remove(at: from)
        options.insert(moved, at: to)
        doc.updateSchema(schema.map { $0.id == g.id ? PropDef(id: g.id, name: g.name, type: g.type, options: options) : $0 })
    }

    func removeColumn(_ name: String, from g: PropDef) {
        for row in doc.rows where (row.props?[g.id]?.display ?? "") == name { doc.setValue(row: row.id, def: g, value: nil) }
        let options = (g.options ?? []).filter { $0.name != name }
        doc.updateSchema(schema.map { $0.id == g.id ? PropDef(id: $0.id, name: $0.name, type: $0.type, options: options) : $0 })
    }
}

/// Una fila de la tabla: resalta al pasar el ratón y muestra «Abrir», como en Notion.
struct DbTableRow: View {
    let row: PageMeta
    let schema: [PropDef]
    let widths: [String: CGFloat]
    var budget: BudgetConfig? = nil
    @ObservedObject var doc: PageDoc
    let onOpen: () -> Void
    @State private var hover = false
    /// La celda que se está editando (su propiedad). Las demás se ven ligeras, con `CellPreview`.
    @State private var editing: String?
    private let gridLine = Color.primary.opacity(0.09)

    /// Pulsar una celda: las casillas cambian al momento; lo demás abre su editor en esa celda.
    private func tap(_ def: PropDef) {
        if def.type == .checkbox {
            doc.setValue(row: row.id, def: def, value: .bool(!(row.props?[def.id]?.isTrue ?? false)))
        } else {
            editing = def.id
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(schema) { def in
                Group {
                    if def.type == .title {
                        HStack(spacing: 6) {
                            if let icon = row.emoji { Text(icon) }
                            CommitField(initial: row.title, placeholder: "Sin título", bold: true) { t in
                                doc.setValue(row: row.id, def: def, value: .text(t))
                            }
                        }
                        // «Abrir» va por encima del final del nombre, como en Notion: así no mueve nada al salir.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .trailing) {
                            if hover {
                                HoverTap(action: onOpen) {
                                    Label("Abrir", systemImage: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(gridLine))
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                    } else if editing == def.id {
                        PropertyEditor(def: def, value: row.props?[def.id], compact: true, activeToggle: budget?.active == def.id,
                                       startOpen: true, onDone: { editing = nil }) { v in
                            doc.setValue(row: row.id, def: def, value: v)
                        }
                        .optionsEditor { options, rename, removed in doc.editOptions(def: def, options: options, rename: rename, removed: removed) }
                    } else {
                        CellPreview(def: def, value: row.props?[def.id], activeToggle: budget?.active == def.id)
                            .contentShape(Rectangle())
                            .onTapGesture { tap(def) }
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: widths[def.id] ?? 180, height: 34, alignment: .leading)
            }
            if let budget {
                let y = Budget.yearly(row, budget)
                Text(y.map(Budget.euros) ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(Budget.isActive(row, budget) ? Color.primary : Color.secondary)
                    .strikethrough(!Budget.isActive(row, budget))
                    .padding(.horizontal, 8)
                    .frame(width: 120, height: 34, alignment: .trailing)
            }
            // La papelera solo sale con el ratón encima, y sin ser un botón del sistema (ver HoverTap): con uno por fila
            // las tablas largas tardaban en abrir y se atascaban al deslizar con el puntero encima.
            ZStack {
                if hover {
                    HoverTap(action: { doc.archiveRow(row.id) }) {
                        Image(systemName: "trash").frame(width: 44, height: 34)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(width: 44)
        }
        .background(hover ? Color.primary.opacity(0.035) : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(gridLine).frame(height: 1) }
        .hoverUnlessScrolling($hover)
        .contextMenu {
            Button("Abrir como página", action: onOpen)
            Button("Archivar la fila") { doc.archiveRow(row.id) }
        }
    }
}

/// Las rayas verticales de un trozo de tabla, de arriba abajo de una vez. Antes cada celda llevaba la suya: en una
/// tabla de 60 filas y 14 columnas eran más de 800 vistas que crear al abrirla y que SwiftUI repasa enteras cada vez
/// que algo de la tabla cambia (al pasar el ratón por una fila, por ejemplo). Así son tantas como columnas.
struct ColumnLines: View {
    let edges: [CGFloat]
    let color: Color

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(edges.enumerated()), id: \.offset) { _, x in
                Rectangle().fill(color).frame(width: 1).offset(x: x - 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// Total de una tabla de gastos: lo que pagas al año y la media al mes (solo gastos activos).
struct BudgetSummary: View {
    let rows: [PageMeta]
    let cfg: BudgetConfig

    var body: some View {
        let t = Budget.total(rows, cfg)
        let missing = rows.filter { !$0.archived && Budget.isActive($0, cfg) && Budget.yearly($0, cfg) == nil }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total al año").font(.caption).foregroundStyle(.secondary)
                    Text(Budget.euros(t.yearly)).font(.system(size: 26, weight: .bold)).monospacedDigit().foregroundStyle(Theme.green)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Media al mes").font(.caption).foregroundStyle(.secondary)
                    Text(Budget.euros(t.yearly / 12)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gastos activos").font(.caption).foregroundStyle(.secondary)
                    Text("\(t.activeCount)").font(.system(size: 20, weight: .semibold)).monospacedDigit()
                }
            }
            if missing > 0 {
                Text("\(missing) \(missing == 1 ? "gasto activo no cuenta" : "gastos activos no cuentan") porque les falta el precio o el periodo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.green.opacity(0.08)))
        .padding(.horizontal, 2).padding(.top, 12)
    }
}

struct BoardCol: Hashable { let key: String; let color: String }

/// Una tarjeta del tablero: un clic la abre; al pasar el ratón salen el lápiz (cambiar el nombre) y los tres puntos.
struct BoardCardRow<Card: View>: View {
    let onOpen: () -> Void
    let onRename: (() -> Void)?
    let onDelete: (() -> Void)?
    @ViewBuilder let card: () -> Card
    @State private var hover = false

    @ViewBuilder
    private var menu: some View {
        Button("Abrir", action: onOpen)
        if let onRename { Button("Cambiar el nombre", action: onRename) }
        if let onDelete {
            Divider()
            Button("Archivar", action: onDelete)
        }
    }

    var body: some View {
        // No es un botón a propósito: un botón se queda el ratón y no dejaría arrastrar la tarjeta a otra columna.
        card()
            .pressGlow(8)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .overlay(alignment: .topTrailing) {
                if hover {
                    HStack(spacing: 0) {
                        if let onRename {
                            Button(action: onRename) {
                                Image(systemName: "pencil").frame(width: 26, height: 22).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Cambiar el nombre")
                            Divider().frame(height: 14)
                        }
                        Menu { menu } label: {
                            Image(systemName: "ellipsis").frame(width: 26, height: 22).contentShape(Rectangle())
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("Opciones")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                    .padding(6)
                }
            }
            .hoverUnlessScrolling($hover)
            .contextMenu { menu }
    }
}

/// Una tarjeta del tablero mientras se le escribe el nombre: Intro (o pulsar fuera) lo guarda.
struct BoardCardEditor: View {
    let initial: String
    let onDone: (String) -> Void
    @State private var text = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    private func finish() {
        guard !finished else { return }
        finished = true
        onDone(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        TextField("Escribe el nombre y pulsa Intro", text: $text)
            .textFieldStyle(.plain)
            .fontWeight(.medium)
            .focused($focused)
            .onSubmit(finish)
            .onChange(of: focused) { if !focused { finish() } }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.green, lineWidth: 1.5))
            .onClickOutside(finish)
            .onAppear {
                text = initial
                DispatchQueue.main.async { focused = true }
            }
    }
}

struct BoardColumn: View {
    let title: String
    let color: String
    let rows: [PageMeta]
    let schema: [PropDef]
    let group: PropDef
    let onOpen: (String) -> Void
    let onDrop: (String) -> Void
    /// Crea una tarjeta y devuelve su id: se queda en el tablero, con el nombre listo para escribirlo.
    let onAdd: () -> String?
    var onRename: ((String, String) -> Void)? = nil
    var onDelete: ((String) -> Void)? = nil
    var onRemoveColumn: (() -> Void)? = nil
    /// Nombre nuevo y, si cambia, color nuevo.
    var onRenameColumn: ((String, String?) -> Void)? = nil
    /// Un paso a la izquierda (-1) o a la derecha (+1).
    var onMoveColumn: ((Int) -> Void)? = nil
    /// Otra columna soltada encima de esta: ocupa su sitio.
    var onDropColumn: ((String) -> Void)? = nil
    var columnKey = ""
    /// Mientras se arrastra esta columna: cuántos huecos lleva recorridos (nil al soltar).
    var onDragColumn: ((Int?) -> Void)? = nil
    /// Cuántos huecos puede moverse como mucho a cada lado.
    var stepsLeft = 0
    var stepsRight = 0
    /// Desplazamiento para dejar sitio a la columna que otro está arrastrando.
    var shift: CGFloat = 0
    /// Tarjetas que llevan algo escrito dentro (id → símbolo): se avisa con un simbolito.
    var marks: [String: String] = [:]
    /// Lo que viaja al arrastrar una columna, para distinguirla de una tarjeta.
    static let columnPrefix = "columna:"
    @State private var targeted = false
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    /// Cuánto se ha desplazado la columna mientras se arrastra de su cabecera.
    @State private var dragX: CGFloat = 0
    /// Ancho de una columna más el hueco hasta la siguiente.
    private static let pitch: CGFloat = 272

    /// Guarda el nombre nuevo de la columna. Vale con Intro o con pulsar en cualquier otro sitio.
    private func commitName() {
        guard renaming else { return }
        renaming = false
        if newName.trimmingCharacters(in: .whitespacesAndNewlines) != title { onRenameColumn?(newName, nil) }
    }
    @State private var hoverHead = false
    /// La tarjeta a la que se le está escribiendo el nombre.
    @State private var editing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if renaming {
                    // El nombre de la columna, editable en el sitio. Se guarda con Intro o al pulsar fuera; Esc lo deja como estaba.
                    TextField("Nombre de la columna", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit { commitName() }
                        .onExitCommand { renaming = false }
                        .onAppear { nameFocused = true }
                        .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                        .onClickOutside { commitName() }
                } else if onRenameColumn != nil {
                    OptionChip(name: title, color: color)
                        .onTapGesture { newName = title; renaming = true }
                        .help("Pulsa para cambiar el nombre. Arrastra la cabecera a los lados para cambiar la columna de sitio.")
                    Text("\(rows.count)").font(.caption).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    if hoverHead {
                        Menu { headMenu } label: { Image(systemName: "ellipsis").frame(width: 22, height: 20).contentShape(Rectangle()) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .foregroundStyle(.secondary).help("Opciones de la columna")
                        Button { editing = onAdd() } label: { Image(systemName: "plus").frame(width: 22, height: 20).contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Tarjeta nueva en esta columna")
                    }
                } else {
                    OptionChip(name: title, color: color)
                    Text("\(rows.count)").font(.caption).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    if hoverHead {
                        Menu { headMenu } label: { Image(systemName: "ellipsis").frame(width: 22, height: 20).contentShape(Rectangle()) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .foregroundStyle(.secondary).help("Opciones de la columna")
                        Button { editing = onAdd() } label: { Image(systemName: "plus").frame(width: 22, height: 20).contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Tarjeta nueva en esta columna")
                    }
                }
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .onHover { inside in
                hoverHead = inside
                // La mano avisa de que la cabecera se puede coger para mover la columna.
                if onMoveColumn != nil, !renaming, dragX == 0 { if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() } }
            }
            .contextMenu { headMenu }
            // La columna se cambia de sitio cogiéndola de su cabecera y llevándola a un lado: se mueve con el ratón
            // y, al soltar, se queda en el hueco más cercano.
            // El recorrido se mide sobre la ventana, no sobre la propia columna: como la columna se mueve con el ratón,
            // medirlo sobre ella la hacía temblar y quedarse corta.
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { value in
                    guard onMoveColumn != nil, !renaming else { return }
                    dragX = value.translation.width
                    NSCursor.closedHand.set()
                    // Las demás columnas se apartan para enseñar dónde va a caer.
                    onDragColumn?(Int((value.translation.width / Self.pitch).rounded()))
                }
                .onEnded { value in
                    guard onMoveColumn != nil, !renaming else { dragX = 0; onDragColumn?(nil); return }
                    let steps = min(max(Int((value.translation.width / Self.pitch).rounded()), -stepsLeft), stepsRight)
                    onDragColumn?(nil)
                    if steps != 0 { onMoveColumn?(steps) }
                    // Ya está en su hueco nuevo: solo le queda recorrer lo que falte hasta encajar.
                    dragX = value.translation.width - CGFloat(steps) * Self.pitch
                    withAnimation(.easeOut(duration: 0.18)) { dragX = 0 }
                    NSCursor.arrow.set()
                })
            ForEach(rows) { row in
                if editing == row.id {
                    BoardCardEditor(initial: row.title) { text in
                        if text != row.title { onRename?(row.id, text) }
                        if editing == row.id { editing = nil }
                    }
                } else {
                    BoardCardRow(onOpen: { onOpen(row.id) },
                                 onRename: onRename == nil ? nil : { editing = row.id },
                                 onDelete: onDelete.map { delete in { delete(row.id) } }) { card(row) }
                        .draggable(row.id)
                }
            }
            Button { editing = onAdd() } label: { Label("Nueva", systemImage: "plus").font(.callout).foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .padding(.horizontal, 4)
        }
        .padding(10)
        .frame(width: 260, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(targeted ? Theme.green.opacity(0.12) : Color.primary.opacity(dragX != 0 ? 0.10 : 0.04)))
        .overlay { if dragX != 0 { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green, lineWidth: 1.5) } }
        .offset(x: dragX + shift)
        // Apartarse se anima; volver a cero al soltar no, porque en ese momento las columnas ya están recolocadas.
        .animation(shift == 0 ? nil : .easeOut(duration: 0.15), value: shift)
        .zIndex(dragX != 0 ? 1 : 0)
        .dropDestination(for: String.self) { ids, _ in
            for id in ids {
                // Puede caer una tarjeta (cambia de columna) u otra columna (cambia de sitio).
                if id.hasPrefix(Self.columnPrefix) { onDropColumn?(String(id.dropFirst(Self.columnPrefix.count))) } else { onDrop(id) }
            }
            return true
        } isTargeted: { targeted = $0 }
    }

    @ViewBuilder
    private var headMenu: some View {
        if let onRenameColumn {
            Button("Cambiar el nombre") { newName = title; renaming = true }
            Menu("Color") {
                ForEach(PageTint.names, id: \.0) { name, label in Button(label) { onRenameColumn(title, name) } }
            }
        }
        if let onMoveColumn {
            Divider()
            Button("Mover a la izquierda") { onMoveColumn(-1) }
            Button("Mover a la derecha") { onMoveColumn(1) }
        }
        if let onRemoveColumn {
            Divider()
            Button("Quitar esta columna", role: .destructive, action: onRemoveColumn)
        }
    }

    private func card(_ row: PageMeta) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((row.emoji.map { $0 + " " } ?? "") + row.displayTitle).fontWeight(.medium)
                Spacer(minLength: 0)
                if let mark = marks[row.id] {
                    Image(systemName: mark).font(.caption).foregroundStyle(.tertiary)
                        .help(mark == "photo" ? "Lleva imágenes dentro" : "Lleva texto dentro")
                }
            }
            ForEach(schema.filter { $0.type != .title && $0.id != group.id }.prefix(3)) { p in
                if let v = row.props?[p.id], !v.display.isEmpty {
                    if p.type == .select || p.type == .multiSelect {
                        HStack(spacing: 4) {
                            ForEach(v.strings, id: \.self) { n in OptionChip(name: n, color: p.options?.first { $0.name == n }?.color ?? "gray") }
                        }
                    } else if p.type == .checkbox {
                        if v.isTrue { Label(p.name, systemImage: "checkmark.square.fill").font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Text(v.display).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
    }
}

// MARK: - Filtros guardados

/// Un filtro de una base, encima de la tabla: «Estado: Hecho». Pulsándolo se cambia; con la ✕ se quita.
struct FilterChip: View {
    let def: PropDef
    let rule: DbFilter
    @Binding var open: Bool
    let onChange: (DbFilter?) -> Void

    var body: some View {
        // Uno a medias (aún sin valor) se ve en gris: todavía no quita ninguna fila.
        let tint = DbRules.isComplete(rule) ? Theme.green : Color.secondary
        HStack(spacing: 5) {
            Button { open = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: def.type.symbol).font(.caption)
                    Text(DbRules.label(rule, def)).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cambiar este filtro")
            Button { onChange(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quitar este filtro")
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.12)))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            FilterEditor(def: def, rule: rule, onChange: onChange, close: { open = false })
        }
    }
}

/// La cajita de un filtro: cómo se compara y con qué. Se aplica al momento; lo escrito, al dejar de teclear.
struct FilterEditor: View {
    let def: PropDef
    let rule: DbFilter
    let onChange: (DbFilter?) -> Void
    let close: () -> Void
    @State private var text = ""
    @State private var day = Date()
    @State private var typing: DispatchWorkItem?
    @State private var removed = false

    private var op: FilterOp { FilterOp(rawValue: rule.op) ?? FilterOp.offered(for: def.type)[0] }
    private var input: FilterInput { op.input(for: def.type) }
    private var isToday: Bool { DbRules.prettyDay(rule.value) == "hoy" || (rule.value ?? "").isEmpty }

    /// El filtro con lo que hay escrito ahora mismo.
    private var current: DbFilter {
        var f = rule
        if input == .text || input == .number {
            f.value = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text.trimmingCharacters(in: .whitespaces)
        }
        return f
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: def.type.symbol).foregroundStyle(.secondary)
                Text(def.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 8)
                Picker("", selection: Binding(get: { op }, set: { change(to: $0) })) {
                    ForEach(FilterOp.offered(for: def.type), id: \.self) { Text($0.label(for: def.type)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            switch input {
            case .none:
                EmptyView()
            case .text, .number:
                TextField(input == .number ? "Número" : "Texto", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitText(); close() }
                    .onChange(of: text) { _, _ in typeSoon() }
            case .day:
                Picker("", selection: Binding(get: { isToday }, set: { today in
                    send(today ? "today" : DbRules.dayString(day))
                })) {
                    Text("Hoy").tag(true)
                    Text("Otro día").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if !isToday {
                    DatePicker("", selection: Binding(get: { day }, set: { day = $0; send(DbRules.dayString($0)) }), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                }
            case .options:
                options
            }
            Button("Quitar filtro", role: .destructive) {
                removed = true
                typing?.cancel()
                onChange(nil)
                close()
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear {
            text = rule.value ?? ""
            day = DbRules.date(rule.value) ?? Date()
        }
        .onDisappear {
            guard !removed else { return }
            commitText()
            // Uno que se deja a medias (abierto y cerrado sin elegir nada) no se queda puesto.
            if !DbRules.isComplete(current) { onChange(nil) }
        }
    }

    @ViewBuilder
    private var options: some View {
        let all = def.options ?? []
        if all.isEmpty {
            Text("Esta propiedad aún no tiene opciones.").font(.callout).foregroundStyle(.secondary)
        } else if all.count > 8 {
            ScrollView { optionList(all) }.frame(height: 230)
        } else {
            optionList(all)
        }
    }

    private func optionList(_ all: [SelectOption]) -> some View {
        let chosen = rule.values ?? []
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(all, id: \.name) { o in
                Button { toggle(o.name) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: chosen.contains(o.name) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(chosen.contains(o.name) ? AnyShapeStyle(Theme.green) : AnyShapeStyle(.secondary))
                        OptionChip(name: o.name, color: o.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggle(_ name: String) {
        var f = rule
        var list = f.values ?? []
        if let i = list.firstIndex(of: name) { list.remove(at: i) } else { list.append(name) }
        f.values = list.isEmpty ? nil : list
        onChange(f)
    }

    private func send(_ value: String) {
        var f = rule
        f.value = value
        if f != rule { onChange(f) }
    }

    /// Cambia la comparación y conserva lo que siga valiendo (el texto escrito, las opciones marcadas, el día).
    private func change(to new: FilterOp) {
        typing?.cancel()
        typing = nil
        var f = DbFilter(prop: def.id, op: new.rawValue)
        switch new.input(for: def.type) {
        case .none: break
        case .options: f.values = rule.values
        case .day: f.value = DbRules.day(rule.value) != nil ? rule.value : "today"
        case .text, .number: f.value = current.value
        }
        if f != rule { onChange(f) }
    }

    private func typeSoon() {
        typing?.cancel()
        let work = DispatchWorkItem { commitText() }
        typing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func commitText() {
        typing?.cancel()
        typing = nil
        guard input == .text || input == .number else { return }
        let f = current
        if f != rule { onChange(f) }
    }
}
