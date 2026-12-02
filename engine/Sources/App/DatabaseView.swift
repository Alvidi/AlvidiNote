import SwiftUI
import AppKit

// MARK: - Editor de un valor (celda o propiedad de fila)

struct PropertyEditor: View {
    let def: PropDef
    let value: PropValue?
    var compact = false
    let onChange: (PropValue?) -> Void
    @State private var showOptions = false

    var body: some View {
        switch def.type {
        case .checkbox:
            Toggle("", isOn: Binding(get: { value?.isTrue ?? false }, set: { onChange(.bool($0)) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
        case .date:
            DateCell(value: value, onChange: onChange)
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
            .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                OptionPicker(def: def, selected: value?.strings ?? []) { names in
                    if def.type == .select {
                        onChange(names.last.map { .text($0) })
                        showOptions = false
                    } else {
                        onChange(names.isEmpty ? nil : .list(names))
                    }
                }
            }
        case .number:
            CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "Vacío") { t in
                let n = Double(t.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
                onChange(n.map { .number($0) })
            }
            .monospacedDigit()
        case .url:
            HStack(spacing: 4) {
                CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "https://") { t in onChange(t.isEmpty ? nil : .text(t)) }
                if let s = value?.display, let url = URL(string: s), url.scheme != nil {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.borderless)
                        .help("Abrir enlace")
                }
            }
        default:
            CommitField(initial: value?.display ?? "", placeholder: compact ? "" : "Vacío") { t in onChange(t.isEmpty ? nil : .text(t)) }
        }
    }
}

/// Campo de texto que guarda al pulsar Intro o al salir del campo.
struct CommitField: View {
    let initial: String
    var placeholder = ""
    var bold = false
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .fontWeight(bold ? .medium : .regular)
            .focused($focused)
            .onAppear { text = initial }
            .onChange(of: initial) { if !focused { text = initial } }
            .onSubmit { commit() }
            .onChange(of: focused) { if !focused { commit() } }
    }

    private func commit() {
        if text != initial { onCommit(text) }
    }
}

struct DateCell: View {
    let value: PropValue?
    let onChange: (PropValue?) -> Void
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    var body: some View {
        if let s = value?.display, let d = Self.fmt.date(from: s) {
            HStack(spacing: 2) {
                DatePicker("", selection: Binding(get: { d }, set: { onChange(.text(Self.fmt.string(from: $0))) }), displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.borderless)
                    .help("Quitar fecha")
            }
        } else {
            Button("Añadir fecha") { onChange(.text(Self.fmt.string(from: Date()))) }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
        }
    }
}

struct OptionPicker: View {
    let def: PropDef
    @State var selected: [String]
    let onChange: ([String]) -> Void
    @State private var query = ""

    init(def: PropDef, selected: [String], onChange: @escaping ([String]) -> Void) {
        self.def = def
        self._selected = State(initialValue: selected)
        self.onChange = onChange
    }

    var body: some View {
        let options = (def.options ?? []).filter { query.isEmpty || norm($0.name).contains(norm(query)) }
        let exact = (def.options ?? []).contains { norm($0.name) == norm(query.trimmingCharacters(in: .whitespaces)) }
        VStack(alignment: .leading, spacing: 4) {
            TextField("Busca o crea una opción", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let q = query.trimmingCharacters(in: .whitespaces)
                    guard !q.isEmpty else { return }
                    toggle((def.options ?? []).first { norm($0.name) == norm(q) }?.name ?? q)
                    query = ""
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(options, id: \.name) { o in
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
        .frame(width: 240)
    }

    private func toggle(_ name: String) {
        if def.type == .select { selected = [name] }
        else if let i = selected.firstIndex(of: name) { selected.remove(at: i) }
        else { selected.append(name) }
        onChange(selected)
    }
}

// MARK: - Base de datos

struct DatabaseView: View {
    @ObservedObject var doc: PageDoc
    @EnvironmentObject var model: AppModel
    @State private var filter = ""
    @State private var sortBy: String?
    @State private var ascending = true
    @State private var renaming: PropDef?
    @State private var newName = ""

    private var schema: [PropDef] { doc.page?.meta.schema ?? [] }
    private var view: DbView { doc.page?.meta.view ?? DbView(kind: "table") }

    private var visibleRows: [PageMeta] {
        var rows = doc.rows.filter { !$0.archived }
        let q = norm(filter.trimmingCharacters(in: .whitespaces))
        if !q.isEmpty {
            rows = rows.filter { norm($0.title + " " + ($0.props?.values.map(\.display).joined(separator: " ") ?? "")).contains(q) }
        }
        if let sortBy, let def = schema.first(where: { $0.id == sortBy }) {
            rows.sort { a, b in
                let va = def.type == .title ? PropValue.text(a.title) : a.props?[def.id]
                let vb = def.type == .title ? PropValue.text(b.title) : b.props?[def.id]
                let r: Bool
                if case .number(let x)? = va, case .number(let y)? = vb { r = x < y }
                else { r = (va?.display ?? "").localizedStandardCompare(vb?.display ?? "") == .orderedAscending }
                return ascending ? r : !r
            }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("", selection: Binding(get: { view.kind }, set: { var v = view; v.kind = $0; doc.setView(v) })) {
                    Label("Tabla", systemImage: "tablecells").tag("table")
                    Label("Tablero", systemImage: "rectangle.split.3x1").tag("board")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                if view.kind == "board" {
                    let selects = schema.filter { $0.type == .select }
                    if selects.count > 1 {
                        Picker("Agrupar por", selection: Binding(get: { groupDef?.id ?? "" }, set: { var v = view; v.groupBy = $0; doc.setView(v) })) {
                            ForEach(selects) { Text($0.name).tag($0.id) }
                        }
                        .fixedSize()
                    }
                }
                Spacer()
                TextField("Filtrar", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                Button { addRow() } label: { Label("Nueva", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.green)
            }

            if view.kind == "board" { board } else { table }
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
        _ = doc.addRow(props: props)
    }

    private func width(_ def: PropDef) -> CGFloat {
        switch def.type {
        case .title: return 260
        case .checkbox: return 90
        case .number: return 120
        case .date: return 170
        default: return 180
        }
    }

    // MARK: Tabla

    private var table: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(schema) { def in
                        header(def)
                            .frame(width: width(def), height: 32, alignment: .leading)
                            .overlay(alignment: .trailing) { Divider() }
                    }
                    Menu {
                        ForEach(PropType.allCases.filter { $0 != .title }) { t in
                            Button { addProperty(t) } label: { Label(t.label, systemImage: t.symbol) }
                        }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 40)
                    .help("Añadir propiedad")
                }
                Divider()
                ForEach(visibleRows) { row in
                    HStack(spacing: 0) {
                        ForEach(schema) { def in
                            Group {
                                if def.type == .title {
                                    HStack(spacing: 4) {
                                        CommitField(initial: row.title, placeholder: "Sin título", bold: true) { t in
                                            doc.setValue(row: row.id, def: def, value: .text(t))
                                        }
                                        Button { model.route = .page(row.id) } label: { Image(systemName: "arrow.up.forward.square") }
                                            .buttonStyle(.borderless)
                                            .foregroundStyle(.secondary)
                                            .help("Abrir como página")
                                    }
                                } else {
                                    PropertyEditor(def: def, value: row.props?[def.id], compact: true) { v in
                                        doc.setValue(row: row.id, def: def, value: v)
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(width: width(def), height: 36, alignment: .leading)
                            .overlay(alignment: .trailing) { Divider() }
                        }
                        Button { doc.archiveRow(row.id) } label: { Image(systemName: "archivebox") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.tertiary)
                            .frame(width: 40)
                            .help("Archivar fila")
                    }
                    Divider()
                }
                Button { addRow() } label: { Label("Nueva fila", systemImage: "plus").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 8).padding(.horizontal, 8)
                if doc.rows.isEmpty {
                    Text("Cada fila es también una página: ábrela para escribir dentro.")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                }
            }
        }
    }

    private func header(_ def: PropDef) -> some View {
        Menu {
            Button("Renombrar…") { newName = def.name; renaming = def }
            Button("Ordenar A → Z") { sortBy = def.id; ascending = true }
            Button("Ordenar Z → A") { sortBy = def.id; ascending = false }
            if sortBy == def.id { Button("Quitar orden") { sortBy = nil } }
            if def.type != .title {
                Menu("Tipo") {
                    ForEach(PropType.allCases.filter { $0 != .title }) { t in
                        Button { changeType(def, t) } label: { Label(t.label + (t == def.type ? "  ✓" : ""), systemImage: t.symbol) }
                    }
                }
                Divider()
                Button("Quitar propiedad", role: .destructive) { doc.updateSchema(schema.filter { $0.id != def.id }) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: def.type.symbol).foregroundStyle(.tertiary)
                Text(def.name).lineLimit(1)
                if sortBy == def.id { Image(systemName: ascending ? "arrow.down" : "arrow.up").foregroundStyle(Theme.green) }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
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

    @ViewBuilder
    private var board: some View {
        if let g = groupDef {
            let columns: [BoardCol] = (g.options ?? []).map { BoardCol(key: $0.name, color: $0.color) } + [BoardCol(key: "", color: "gray")]
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(columns, id: \.key) { col in
                        let items = visibleRows.filter { ($0.props?[g.id]?.display ?? "") == col.key }
                        if !(col.key.isEmpty && items.isEmpty && !(g.options ?? []).isEmpty) {
                            BoardColumn(title: col.key.isEmpty ? "Sin \(g.name.lowercased())" : col.key, color: col.color, rows: items, schema: schema, group: g,
                                        onOpen: { model.route = .page($0) },
                                        onDrop: { id in doc.setValue(row: id, def: g, value: col.key.isEmpty ? nil : .text(col.key)) },
                                        onAdd: {
                                            if let id = doc.addRow(props: col.key.isEmpty ? nil : [g.id: .text(col.key)]) { model.route = .page(id) }
                                        })
                        }
                    }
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

struct BoardCol: Hashable { let key: String; let color: String }

struct BoardColumn: View {
    let title: String
    let color: String
    let rows: [PageMeta]
    let schema: [PropDef]
    let group: PropDef
    let onOpen: (String) -> Void
    let onDrop: (String) -> Void
    let onAdd: () -> Void
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                OptionChip(name: title, color: color)
                Text("\(rows.count)").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4)
            ForEach(rows) { row in
                Button { onOpen(row.id) } label: { card(row) }
                    .buttonStyle(.plain)
                    .draggable(row.id)
            }
            Button(action: onAdd) { Label("Nueva", systemImage: "plus").font(.callout).foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .padding(.horizontal, 4)
        }
        .padding(10)
        .frame(width: 260, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(targeted ? Theme.green.opacity(0.12) : Color.primary.opacity(0.04)))
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { onDrop(id) }
            return true
        } isTargeted: { targeted = $0 }
    }

    private func card(_ row: PageMeta) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text((row.icon.map { $0 + " " } ?? "") + row.displayTitle).fontWeight(.medium)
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
