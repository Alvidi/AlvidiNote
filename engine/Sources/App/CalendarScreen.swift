import SwiftUI
import AppKit
import EventKit
import UniformTypeIdentifiers

// MARK: - Pantalla

struct CalendarScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case month = "Mes", week = "Semana"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: CalendarStore
    @AppStorage("calendarioVista") private var modeRaw = Mode.month.rawValue
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var draft: EventDraft?
    @State private var showTags = false
    @State private var pendingMove: PendingMove?
    /// Vista de mes: la semana que está arriba del todo (0 = la semana de hoy). Se mueve al deslizar.
    @State private var topWeek: Int? = CalendarScreen.weekOfMonthStart(for: Date())
    /// Vista de semana: la semana que se ve.
    @State private var week = 0
    @State private var overGrid = false
    @State private var wheel = WheelMonitor()

    private var mode: Mode { Mode(rawValue: modeRaw) ?? .month }
    private static var cal: Calendar { Calendar.current }
    private var cal: Calendar { Calendar.current }
    /// Semanas que se pueden recorrer hacia atrás y hacia delante (unos diez años a cada lado).
    private static let range = -520...520

    var body: some View {
        Group {
            if store.hasAccess { content } else { CalendarAccessView() }
        }
            .onAppear {
                // Deslizar con dos dedos pasa de semana en semana o, en la vista de mes, de mes en mes
                // (un gesto, un mes: la inercia no cuenta).
                wheel.oneStepPerGesture = { mode == .month }
                wheel.start { delta in
                    guard overGrid, draft == nil, !showTags else { return false }
                    if delta != 0 { step(delta) }
                    return true
                }
            }
            .onDisappear { wheel.stop() }
            .onChange(of: store.jump, initial: true) { _, day in
                guard let day else { return }
                selected = cal.startOfDay(for: day)
                week = Self.weekIndex(of: day)
                topWeek = Self.weekOfMonthStart(for: day)
                store.jump = nil
            }
            .navigationTitle("Calendario")
            // Con un evento señalado: ⌘C lo copia, ⌘V lo pega en el día elegido y Esc lo suelta.
            .background {
                if draft == nil, !showTags {
                    Group {
                        Button("") { store.copy() }
                            .keyboardShortcut("c", modifiers: .command)
                            .disabled(store.picked.isEmpty)
                        Button("") { store.paste(on: selected) }
                            .keyboardShortcut("v", modifiers: .command)
                            .disabled(store.copied.isEmpty)
                        Button("") { store.askDelete = true }
                            .keyboardShortcut(.delete, modifiers: [])
                            .disabled(store.picked.isEmpty)
                        Button("") { store.picked = [] }
                            .keyboardShortcut(.cancelAction)
                            .disabled(store.picked.isEmpty)
                    }
                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDisappear { store.picked = [] }
            .modifier(DeletePickedDialog())
            .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
            .confirmationDialog("Este evento se repite", isPresented: Binding(get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } }), titleVisibility: .visible) {
                Button("Mover solo este") { if let m = pendingMove { store.save(m.moved, original: m.original) }; pendingMove = nil }
                Button("Mover este y los siguientes") { if let m = pendingMove { store.save(m.moved, original: m.original, future: true) }; pendingMove = nil }
                Button("Cancelar", role: .cancel) { pendingMove = nil }
            } message: {
                Text("¿Lo cambio de día solo esta vez o también en las repeticiones que vienen después?")
            }
            .alert("No se ha podido", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
                Button("Vale", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
    }

    // MARK: Semanas

    /// El lunes (o primer día de la semana) de la semana número `index`, contando desde la de hoy.
    private static func weekStart(_ index: Int) -> Date {
        let today = cal.startOfDay(for: Date())
        let lead = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        return cal.date(byAdding: .day, value: index * 7 - lead, to: today) ?? today
    }

    private static func weekIndex(of date: Date) -> Int {
        let days = cal.dateComponents([.day], from: weekStart(0), to: cal.startOfDay(for: date)).day ?? 0
        return Int(floor(Double(days) / 7))
    }

    /// La semana en la que cae el día 1 del mes de `date`.
    private static func weekOfMonthStart(for date: Date) -> Int {
        weekIndex(of: cal.dateInterval(of: .month, for: date)?.start ?? date)
    }

    private func days(ofWeek index: Int) -> [Date] {
        let start = Self.weekStart(index)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    /// El mes que manda en pantalla: el del centro de lo que se ve.
    private var shownMonth: Date {
        cal.date(byAdding: .day, value: 3, to: Self.weekStart((topWeek ?? 0) + 2)) ?? Date()
    }

    private var title: String {
        if mode == .month { return Fecha.capitalized(Fecha.month.string(from: shownMonth)) }
        let d = days(ofWeek: week)
        guard let a = d.first, let b = d.last else { return "" }
        return Fecha.dayShort.string(from: a) + " – " + Fecha.dayShort.string(from: b) + " " + String(cal.component(.year, from: b))
    }

    private func step(_ delta: Int) {
        if mode == .month {
            let target = cal.date(byAdding: .month, value: delta, to: shownMonth) ?? shownMonth
            topWeek = Self.weekOfMonthStart(for: target)
        } else {
            week += delta
        }
    }

    private func goToday() {
        selected = cal.startOfDay(for: Date())
        week = 0
        topWeek = Self.weekOfMonthStart(for: Date())
    }

    private func create(on day: Date) {
        draft = EventDraft(event: store.newEvent(on: day), isNew: true)
    }

    /// Lleva un evento arrastrado a otro día, a la misma hora y con la misma duración.
    private func move(_ event: CalEvent, to day: Date) {
        let from = cal.startOfDay(for: event.shownOn ?? event.start)
        let shift = cal.dateComponents([.day], from: from, to: cal.startOfDay(for: day)).day ?? 0
        guard shift != 0 else { Journal.log("Calendario: arrastra «\(event.title)» y lo suelta en su mismo día"); return }
        // Si el que se arrastra es uno de varios señalados, se mueven todos los mismos días.
        if store.isPicked(event), store.picked.count > 1 {
            let group = store.picked.filter { $0.page == nil && (store.tag($0.tag)?.editable ?? true) }
            Journal.log("Calendario: arrastra \(group.count) eventos señalados \(shift) días")
            for e in group {
                var moved = e
                moved.start = cal.date(byAdding: .day, value: shift, to: e.start) ?? e.start
                moved.end = cal.date(byAdding: .day, value: shift, to: e.end) ?? e.end
                store.save(moved, original: e)
            }
            store.picked = []
            selected = cal.startOfDay(for: day)
            return
        }
        Journal.log("Calendario: arrastra «\(event.title)» \(shift) días" + ((store.tag(event.tag)?.editable ?? true) ? "" : " — rechazado: calendario de solo lectura"))
        guard store.tag(event.tag)?.editable ?? true else {
            store.errorMessage = "Ese evento es de un calendario de solo lectura y no se puede mover."
            return
        }
        var moved = event
        moved.start = cal.date(byAdding: .day, value: shift, to: event.start) ?? event.start
        moved.end = cal.date(byAdding: .day, value: shift, to: event.end) ?? event.end
        selected = cal.startOfDay(for: day)
        store.picked = []
        if event.isSeries {
            // Si se repite, hay que preguntar a cuáles afecta.
            pendingMove = PendingMove(original: event, moved: moved)
        } else {
            store.save(moved, original: event)
        }
    }

    // MARK: Vista

    private var header: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 26, weight: .bold))
            Spacer()
            SoloButton(kind: .calendar)
            Button { showTags.toggle() } label: { Label("Calendarios", systemImage: "checklist") }
                .popover(isPresented: $showTags, arrowEdge: .bottom) { TagManager().environmentObject(store) }
            Picker("Vista", selection: $modeRaw) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 0) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.help("Anterior")
                Button("Hoy") { goToday() }
                Button { step(1) } label: { Image(systemName: "chevron.right") }.help("Siguiente")
            }
            Button { create(on: selected) } label: { Label("Nuevo evento", systemImage: "plus") }
                .buttonStyle(.borderedProminent).tint(Theme.green)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
    }

    private var content: some View {
        let _ = store.revision
        let today = cal.startOfDay(for: Date())
        return VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(days(ofWeek: 0), id: \.self) { day in
                            Text(Fecha.capitalized(Fecha.weekday.string(from: day)).replacingOccurrences(of: ".", with: ""))
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.bottom, 6)
                        }
                    }
                    GeometryReader { geo in
                        if mode == .month {
                            monthScroll(today, geo.size.height)
                        } else {
                            weekRow(week, today, height: geo.size.height, month: nil)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18)))
                    .onHover { overGrid = $0 }
                }
                .padding(.leading, 20).padding(.trailing, 12).padding(.bottom, 16)
                Divider()
                VStack(spacing: 0) {
                    MiniMonth(selected: selected) { day in
                        selected = day
                        week = Self.weekIndex(of: day)
                        topWeek = Self.weekOfMonthStart(for: day)
                    }
                    .padding(14)
                    Divider()
                    DayPanel(day: selected, events: store.events(on: selected),
                             onOpen: { if !store.openLinked($0) { draft = EventDraft(event: $0, isNew: false) } },
                             onNew: { create(on: selected) })
                }
                .frame(width: 270)
            }
        }
    }

    /// Vista de mes: seis semanas fijas. Se cambia de mes con las flechas de arriba; no se desliza.
    /// Las casillas que sobran son del mes de al lado y, al pulsarlas, llevan a ese mes.
    private func monthScroll(_ today: Date, _ total: CGFloat) -> some View {
        let height = max(60, total / 6)
        let month = shownMonth
        let first = topWeek ?? 0
        return VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { offset in
                weekRow(first + offset, today, height: height, month: month)
            }
        }
        .onAppear { store.prefetch(around: month, months: 2) }
        .onChange(of: month) { store.prefetch(around: month, months: 2) }
    }

    private func weekRow(_ index: Int, _ today: Date, height: CGFloat, month: Date?) -> some View {
        let perLine: CGFloat = mode == .month ? 19 : 34
        return WeekRow(days: days(ofWeek: index), today: today, selected: selected, month: month,
                       lines: max(1, Int((height - 36) / perLine)), detailed: mode == .week,
                       height: height, revision: store.revision, hidden: store.hiddenTags, canPaste: !store.copied.isEmpty,
                       onSelect: { day in
                           selected = day
                           if !store.picked.isEmpty, !store.justTappedEvent { store.picked = [] }
                           if mode == .month, !cal.isDate(day, equalTo: shownMonth, toGranularity: .month) {
                               topWeek = Self.weekOfMonthStart(for: day)
                           }
                       },
                       // Un doble clic sobre un evento lo abre; no crea otro encima.
                       onCreate: { if !store.justTappedEvent { selected = $0; create(on: $0) } },
                       onOpen: { if !store.openLinked($0) { draft = EventDraft(event: $0, isNew: false) } },
                       onMove: { event, day in move(event, to: day) },
                       onPaste: { selected = $0; store.paste(on: $0) })
            .equatable()
    }
}

/// Una semana del calendario. Solo se repinta si cambia algo de lo que enseña:
/// así deslizar el mes va fluido aunque haya muchas semanas.
private struct WeekRow: View, Equatable {
    let days: [Date]
    let today: Date
    let selected: Date
    let month: Date?
    let lines: Int
    let detailed: Bool
    let height: CGFloat
    let revision: Int
    let hidden: Set<String>
    let canPaste: Bool
    let onSelect: (Date) -> Void
    let onCreate: (Date) -> Void
    let onOpen: (CalEvent) -> Void
    let onMove: (CalEvent, Date) -> Void
    let onPaste: (Date) -> Void
    @EnvironmentObject var store: CalendarStore

    static func == (a: WeekRow, b: WeekRow) -> Bool {
        let cal = Calendar.current
        func monthKey(_ d: Date?) -> Int { d.map { cal.component(.year, from: $0) * 12 + cal.component(.month, from: $0) } ?? 0 }
        // La selección solo importa si cae (o caía) en esta semana.
        let touched = a.days.contains(a.selected) || b.days.contains(b.selected)
        return a.days == b.days && a.today == b.today && (!touched || a.selected == b.selected)
            && monthKey(a.month) == monthKey(b.month) && a.lines == b.lines && a.detailed == b.detailed
            && a.height == b.height && a.revision == b.revision && a.hidden == b.hidden && a.canPaste == b.canPaste
    }

    /// Un evento de varios días dentro de esta semana: de qué columna a cuál y en qué fila va su barra.
    struct Bar: Identifiable {
        let event: CalEvent
        let from: Int
        let to: Int
        let lane: Int
        var id: String { event.id }
    }

    /// Busca los eventos que salen en dos días o más de la semana y les reparte fila, sin que se pisen.
    static func bars(_ perDay: [[CalEvent]]) -> [Bar] {
        var first: [String: Int] = [:], last: [String: Int] = [:], sample: [String: CalEvent] = [:]
        for (index, list) in perDay.enumerated() {
            for e in list {
                if first[e.id] == nil { first[e.id] = index; sample[e.id] = e }
                last[e.id] = index
            }
        }
        let ids = first.keys.filter { (last[$0] ?? 0) > (first[$0] ?? 0) }
            .sorted { a, b in (first[a] ?? 0, -(last[a] ?? 0), a) < (first[b] ?? 0, -(last[b] ?? 0), b) }
        var lanes: [Int] = []
        var out: [Bar] = []
        for id in ids {
            guard let from = first[id], let to = last[id], let event = sample[id] else { continue }
            let lane = lanes.firstIndex { $0 < from } ?? lanes.count
            if lane == lanes.count { lanes.append(to) } else { lanes[lane] = to }
            out.append(Bar(event: event, from: from, to: to, lane: lane))
        }
        return out
    }

    /// La barra de un evento de varios días: una sola pieza que cruza las casillas.
    private func barView(_ bar: Bar, column: CGFloat) -> some View {
        let event = bar.event
        return HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5).fill(store.color(of: event)).frame(width: 3)
            Text(event.title.isEmpty ? "Sin título" : event.title).font(.caption).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1.5).padding(.trailing, 3)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .windowBackgroundColor)))
        .background(RoundedRectangle(cornerRadius: 3).fill(store.color(of: event).opacity(0.3)))
        .overlay(RoundedRectangle(cornerRadius: 3).fill(store.color(of: event).opacity(0.26)).allowsHitTesting(false))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.green, lineWidth: store.isPicked(event) ? 1.5 : 0))
        .contentShape(Rectangle())
        .onTapGesture { store.tap(event) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { store.touched(); onOpen(event) })
        .onDrag {
            store.dragging = event.page == nil ? event : nil
            return NSItemProvider(object: event.id as NSString)
        }
        // Soltar otro evento encima de la barra cuenta como soltarlo en el día que hay debajo.
        .onDrop(of: [UTType.plainText, UTType.text], isTargeted: nil) { _, location in
            guard let dragged = store.dragging, column > 0 else { return false }
            store.dragging = nil
            let index = min(bar.to, max(bar.from, bar.from + Int(location.x / column)))
            onMove(dragged, days[index])
            return true
        }
        .help(event.title + " · varios días")
        .eventMenu(event, onEdit: { onOpen(event) })
    }

    var body: some View {
        let cal = Calendar.current
        let perDay = days.map { store.events(on: $0) }
        let bars = Self.bars(perDay)
        let long = Set(bars.map(\.id))
        // Filas que se dejan para las barras; si hay más, cuentan en «y N más».
        let cap = max(1, lines - 1)
        let chipHeight: CGFloat = detailed ? 30 : 16
        HStack(spacing: 0) {
            ForEach(Array(days.indices), id: \.self) { index in
                let day = days[index]
                let over = bars.filter { $0.from <= index && index <= $0.to }
                DayCell(day: day,
                        dimmed: month.map { !cal.isDate(day, equalTo: $0, toGranularity: .month) } ?? false,
                        isToday: day == today, isSelected: day == selected,
                        events: perDay[index].filter { !long.contains($0.id) }, all: perDay[index], lines: lines, detailed: detailed,
                        reserved: min(cap, (over.map(\.lane).max() ?? -1) + 1),
                        hiddenLong: over.filter { $0.lane >= cap }.count,
                        onOpen: onOpen, onMove: onMove)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(day) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { onCreate(day) })
                    .contextMenu {
                        Button { onCreate(day) } label: { Label("Nuevo evento", systemImage: "plus") }
                        Button { onPaste(day) } label: { Label("Pegar", systemImage: "doc.on.clipboard") }
                            .disabled(!canPaste)
                    }
            }
        }
        .overlay(alignment: .topLeading) {
            if !bars.isEmpty {
                GeometryReader { geo in
                    let column = geo.size.width / CGFloat(max(days.count, 1))
                    ForEach(bars.filter { $0.lane < cap }) { bar in
                        barView(bar, column: column)
                            .frame(width: max(10, CGFloat(bar.to - bar.from + 1) * column - 12), height: chipHeight)
                            .offset(x: CGFloat(bar.from) * column + 6, y: 33 + CGFloat(bar.lane) * (chipHeight + 3))
                    }
                }
            }
        }
        .frame(height: height)
    }
}

/// Un evento que se repite, a medio mover: falta saber a cuáles afecta.
struct PendingMove {
    let original: CalEvent
    let moved: CalEvent
}

/// Escucha la rueda del ratón o el trackpad y avisa cada vez que se ha «pasado» una semana.
final class WheelMonitor {
    private var monitor: Any?
    private var acc: CGFloat = 0
    private var fired = false
    private var lastNotch = Date.distantPast
    /// Cuando devuelve cierto, cada gesto cuenta como un solo paso, por largo que sea.
    var oneStepPerGesture: () -> Bool = { false }

    /// `handler` recibe +1 (hacia delante) o -1 (hacia atrás) y devuelve si se ha hecho cargo.
    func start(_ handler: @escaping (Int) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            // Si no estamos sobre el calendario, el evento sigue su camino.
            if !handler(0) { self.acc = 0; self.fired = false; return event }
            let precise = event.hasPreciseScrollingDeltas
            let dy = event.scrollingDeltaY * (precise ? 1 : 60)
            if self.oneStepPerGesture() {
                if precise {
                    // Trackpad o Magic Mouse: un gesto, un paso. Lo que sigue por inercia se descarta.
                    if event.phase == .began || event.phase == .mayBegin { self.acc = 0; self.fired = false }
                    if event.momentumPhase.isEmpty, !self.fired {
                        self.acc += dy
                        if abs(self.acc) >= 36 {
                            self.fired = true
                            _ = handler(self.acc > 0 ? -1 : 1)
                        }
                    }
                    if event.phase == .ended || event.phase == .cancelled { self.acc = 0 }
                } else if dy != 0, Date().timeIntervalSince(self.lastNotch) > 0.18 {
                    // Rueda de ratón: un paso por muesca, sin encadenar varios de golpe.
                    self.lastNotch = Date()
                    _ = handler(dy > 0 ? -1 : 1)
                }
                return nil
            }
            guard dy != 0 else { return event }
            self.acc += dy
            let threshold: CGFloat = 60
            while self.acc >= threshold { _ = handler(-1); self.acc -= threshold }
            while self.acc <= -threshold { _ = handler(1); self.acc += threshold }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        acc = 0
    }

    deinit { stop() }
}

/// Un día en la rejilla: su número y los eventos que caben.
private struct DayCell: View {
    let day: Date
    let dimmed: Bool
    let isToday: Bool
    let isSelected: Bool
    let events: [CalEvent]
    /// Todo lo del día, también lo de varios días: es lo que enseña la lista de «y N más».
    var all: [CalEvent] = []
    let lines: Int
    let detailed: Bool
    /// Filas que ocupan arriba las barras de los eventos de varios días (las pinta la semana, por encima).
    var reserved = 0
    /// Barras que no caben y cuentan en «y N más».
    var hiddenLong = 0
    let onOpen: (CalEvent) -> Void
    /// Se soltó un evento arrastrado sobre este día.
    var onMove: (CalEvent, Date) -> Void = { _, _ in }
    @EnvironmentObject var store: CalendarStore
    @State private var targeted = false
    /// La lista con todo lo del día, que se abre al pulsar «y N más».
    @State private var showAll = false

    var body: some View {
        let room = max(0, lines - reserved)
        let shown = events.count > room || hiddenLong > 0 ? Array(events.prefix(max(0, room - 1))) : events
        let hidden = events.count - shown.count + hiddenLong
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
            Text(String(Calendar.current.component(.day, from: day)))
                .font(.callout.weight(isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Color(nsColor: .windowBackgroundColor) : (dimmed ? Color.secondary.opacity(0.55) : Color.primary))
                .frame(minWidth: 24, minHeight: 24)
                .background(Circle().fill(isToday ? Theme.green : Color.clear))
            // El día 1 lleva el nombre del mes, para no perderse al deslizar.
            if Calendar.current.component(.day, from: day) == 1 {
                Text(Fecha.monthShort.string(from: day).replacingOccurrences(of: ".", with: "")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            }
            if reserved > 0 {
                // El hueco de las barras de varios días.
                Color.clear.frame(height: CGFloat(reserved) * ((detailed ? 30 : 16) + 3) - 3)
            }
            ForEach(shown) { event in
                chip(event)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.green, lineWidth: store.isPicked(event) ? 1.5 : 0))
                    .contentShape(Rectangle())
                    // Un clic lo señala (para copiarlo o arrastrarlo); dos lo abren.
                    .onTapGesture { store.tap(event) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { store.touched(); onOpen(event) })
                    // Arrastrar a otro día: conserva la hora y la duración.
                    .onDrag {
                        // Las fechas que vienen de una base de datos se cambian en su página, no arrastrando.
                        store.dragging = event.page == nil ? event : nil
                        return NSItemProvider(object: event.id as NSString)
                    } preview: {
                        chip(event).frame(width: 150).padding(4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor)))
                    }
                    .help(event.title + " · " + Fecha.timeRange(event))
                    .eventMenu(event, onEdit: { onOpen(event) })
            }
            if hidden > 0 {
                // Lo que no cabe en la casilla se abre aquí: se ve entero y se puede abrir o arrastrar a otro día.
                Button { showAll = true } label: {
                    Text("y \(hidden) más").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.leading, 8).padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ver todo lo de este día")
                .popover(isPresented: $showAll, arrowEdge: .bottom) { allOfDay }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        // El cuadradito ocupa toda su casilla: así el fondo y los bordes forman una rejilla limpia.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(targeted ? Theme.green.opacity(0.28) : (isSelected ? Theme.green.opacity(0.14) : (dimmed ? Color.black.opacity(0.12) : Color.primary.opacity(0.03))))
        .overlay(Rectangle().stroke(targeted || isSelected ? Theme.green.opacity(0.8) : Color.primary.opacity(0.14), lineWidth: targeted || isSelected ? 1.5 : 0.5))
        .onDrop(of: [UTType.plainText, UTType.text], isTargeted: $targeted) { _ in
            guard let event = store.dragging else {
                Journal.log("Calendario: se suelta algo en un día pero no hay evento arrastrable (una fecha de una base de datos se cambia en su página)")
                return false
            }
            store.dragging = nil
            onMove(event, day)
            return true
        }
    }

    /// Todo lo del día en una lista: cada evento se señala con un clic, se abre con dos y se arrastra a otro día.
    private var allOfDay: some View {
        let list = all.isEmpty ? events : all
        return VStack(alignment: .leading, spacing: 6) {
            Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(list) { event in
                        EventRow(event: event)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.green, lineWidth: store.isPicked(event) ? 1.5 : 0))
                            .onTapGesture { store.tap(event) }
                            .simultaneousGesture(TapGesture(count: 2).onEnded { store.touched(); showAll = false; onOpen(event) })
                            .onDrag {
                                store.dragging = event.page == nil ? event : nil
                                // La lista se quita de en medio para poder soltar en cualquier día.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { showAll = false }
                                return NSItemProvider(object: event.id as NSString)
                            } preview: {
                                chip(event).frame(width: 150).padding(4)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor)))
                            }
                            .eventMenu(event, onEdit: { showAll = false; onOpen(event) })
                    }
                }
            }
            .frame(maxHeight: 360)
        }
        .padding(12)
        .frame(width: 300)
        .environmentObject(store)
    }

    /// La pastilla de un evento dentro de la casilla.
    private func chip(_ event: CalEvent) -> some View {
                    HStack(alignment: .top, spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5).fill(store.color(of: event)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                // En el mes, los eventos con hora la llevan delante.
                                if !detailed && !event.allDay && Calendar.current.isDate(event.start, inSameDayAs: day) {
                                    Text(Fecha.time.string(from: event.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(event.title.isEmpty ? "Sin título" : event.title).font(.caption).lineLimit(1)
                            }
                            if detailed { Text(Fecha.timeRange(event)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 1.5).padding(.trailing, 3)
                    .frame(height: detailed ? 30 : 16)
                    .background(RoundedRectangle(cornerRadius: 3).fill(store.color(of: event).opacity(0.16)))
                    .opacity(dimmed ? 0.6 : 1)
    }
}

/// Una fila con un evento: color, título y hora.
private struct EventRow: View {
    let event: CalEvent
    @EnvironmentObject var store: CalendarStore
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(store.color(of: event)).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title.isEmpty ? "Sin título" : event.title).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Text(Fecha.timeRange(event))
                    if event.isSeries { Image(systemName: "repeat") }
                    if event.alert != nil { Image(systemName: "bell") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !event.place.isEmpty { Text(event.place).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let tag = store.tag(event.tag) {
                Text(tag.name).font(.caption2.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(tag.color.opacity(0.25)))
            }
        }
        .padding(8)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .contentShape(Rectangle())
    }
}

/// A la derecha: todo lo del día elegido.
private struct DayPanel: View {
    let day: Date
    let events: [CalEvent]
    let onOpen: (CalEvent) -> Void
    let onNew: () -> Void
    @EnvironmentObject var store: CalendarStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(.headline)
                if events.isEmpty {
                    Text("Nada este día.").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(events) { event in
                    EventRow(event: event)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.green, lineWidth: store.isPicked(event) ? 1.5 : 0))
                        .onTapGesture { store.tap(event) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { store.touched(); onOpen(event) })
                        .eventMenu(event, onEdit: { onOpen(event) })
                }
                Button { onNew() } label: { Label("Nuevo evento este día", systemImage: "plus") }
                    .buttonStyle(.borderless)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Mes pequeño para moverse rápido

/// Un mes en pequeño: flechas para cambiar de mes, hoy marcado y un punto en los días con eventos.
struct MiniMonth: View {
    let selected: Date
    let onPick: (Date) -> Void
    @EnvironmentObject var store: CalendarStore
    @State private var month = Date()

    private var cal: Calendar { Calendar.current }

    private var days: [Date] {
        guard let first = cal.dateInterval(of: .month, for: month)?.start else { return [] }
        let start = cal.startOfDay(for: first)
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        return (0..<42).compactMap { cal.date(byAdding: .day, value: $0 - lead, to: start) }
    }

    var body: some View {
        let _ = store.revision
        let shown = days
        let today = cal.startOfDay(for: Date())
        VStack(spacing: 6) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                Text(Fecha.month.string(from: month)).font(.callout.weight(.medium))
                    .onTapGesture { month = Date(); onPick(today) }
                    .help("Volver a hoy")
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
            }
            HStack(spacing: 0) {
                ForEach(Array(shown.prefix(7)), id: \.self) { day in
                    Text(Fecha.weekday.string(from: day).replacingOccurrences(of: ".", with: ""))
                        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<6, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(Array(shown.dropFirst(row * 7).prefix(7)), id: \.self) { day in
                        dayButton(day, today)
                    }
                }
            }
        }
        .onChange(of: selected) { _, new in
            if !cal.isDate(new, equalTo: month, toGranularity: .month) { month = new }
        }
        .onAppear { month = selected }
    }

    private func shift(_ delta: Int) {
        month = cal.date(byAdding: .month, value: delta, to: month) ?? month
    }

    private func dayButton(_ day: Date, _ today: Date) -> some View {
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isToday = day == today
        let isSelected = cal.isDate(day, inSameDayAs: selected)
        let busy = !store.events(on: day).isEmpty
        return Button { onPick(day) } label: {
            VStack(spacing: 1) {
                Text(String(cal.component(.day, from: day)))
                    .font(.callout.weight(isToday || isSelected ? .bold : .regular))
                    .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary : Color.secondary.opacity(0.5)))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(isToday ? Theme.green : (isSelected ? Color.primary.opacity(0.15) : Color.clear)))
                Circle().fill(busy ? Theme.green.opacity(inMonth ? 0.9 : 0.4) : Color.clear).frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Botón derecho sobre un evento

private struct EventMenu: ViewModifier {
    let event: CalEvent
    let onEdit: () -> Void
    @EnvironmentObject var store: CalendarStore

    func body(content: Content) -> some View {
        let editable = store.tag(event.tag)?.editable ?? true
        let many = store.isPicked(event) && store.picked.count > 1
        content.contextMenu {
            if many {
                // Con varios señalados, el menú actúa sobre todos.
                Button { store.copy(event) } label: { Label("Copiar \(store.picked.count) eventos", systemImage: "doc.on.doc") }
                Divider()
                Button(role: .destructive) { store.askDelete = true } label: { Label("Eliminar \(store.picked.count) eventos…", systemImage: "trash") }
            } else if event.page != nil {
                Button { onEdit() } label: { Label("Abrir la página", systemImage: "doc.text") }
            } else {
                Button { onEdit() } label: { Label(editable ? "Editar" : "Ver", systemImage: "pencil") }
                Button { store.copy(event) } label: { Label("Copiar", systemImage: "doc.on.doc") }
            }
            if !many, editable, event.page == nil, !event.isSeries, event.ek != nil, store.daysCovered(by: event).count > 1 {
                Button { store.split(event) } label: { Label("Partir en días sueltos", systemImage: "square.split.2x1") }
            }
            if !many, editable, event.page == nil {
                Divider()
                if event.isSeries {
                    Button(role: .destructive) { store.delete(event) } label: { Label("Eliminar solo este", systemImage: "trash") }
                    Button(role: .destructive) { store.delete(event, future: true) } label: { Label("Eliminar este y los siguientes", systemImage: "trash.slash") }
                } else {
                    Button(role: .destructive) { store.delete(event) } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
        }
    }
}

/// La pregunta antes de eliminar los eventos señalados.
struct DeletePickedDialog: ViewModifier {
    @EnvironmentObject var store: CalendarStore

    func body(content: Content) -> some View {
        let count = store.picked.filter { $0.page == nil && (store.tag($0.tag)?.editable ?? true) }.count
        content.confirmationDialog(count == 1 ? "¿Eliminar «\(store.picked.first?.title ?? "")»?" : "¿Eliminar \(count) eventos?",
                                   isPresented: $store.askDelete, titleVisibility: .visible) {
            Button(count == 1 ? "Eliminar" : "Eliminar los \(count)", role: .destructive) { store.deletePicked() }
                .disabled(count == 0)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(count == 0 ? "Lo señalado es de un calendario de solo lectura y no se puede eliminar."
                 : "Se quitan también del calendario del Mac. De un evento que se repite solo se quita ese día.")
        }
    }
}

private extension View {
    func eventMenu(_ event: CalEvent, onEdit: @escaping () -> Void) -> some View {
        modifier(EventMenu(event: event, onEdit: onEdit))
    }
}

// MARK: - Calendarios (hacen de etiquetas)

/// Los calendarios de cada cuenta, con una casilla para mostrarlos u ocultarlos.
private struct TagManager: View {
    @EnvironmentObject var store: CalendarStore
    @State private var newName = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Calendarios").font(.headline)
            if store.tags.isEmpty {
                Text("Este Mac todavía no tiene ningún calendario.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(store.accounts, id: \.title) { account in
                VStack(alignment: .leading, spacing: 5) {
                    Text(account.title).font(.caption).foregroundStyle(.secondary)
                    ForEach(account.tags) { tag in
                        Toggle(isOn: Binding(
                            get: { !store.hiddenTags.contains(tag.id) },
                            set: { if $0 { store.hiddenTags.remove(tag.id) } else { store.hiddenTags.insert(tag.id) } })) {
                            HStack(spacing: 6) {
                                Circle().fill(tag.color).frame(width: 10, height: 10)
                                Text(tag.name).lineLimit(1)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Divider()
            HStack {
                TextField("Nuevo calendario", text: $newName).onSubmit { add() }
                Button("Crear") { add() }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Abrir Google Calendar") { if let url = URL(string: "https://calendar.google.com/calendar/u/0/r/settings/createcalendar") { NSWorkspace.shared.open(url) } }
                    .buttonStyle(.borderless)
            }
            Button("Añadir una cuenta en este Mac…") { CalendarStore.openInternetAccounts() }.buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func add() {
        if let error = store.createCalendar(named: newName) { message = error } else { message = ""; newName = "" }
    }
}

/// Antes de tener permiso: qué hace falta y cómo darlo.
private struct CalendarAccessView: View {
    @EnvironmentObject var store: CalendarStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Calendario").font(.system(size: 34, weight: .bold)).padding(.top, 48)
                Text("AlvidiNote usa los calendarios que ya tiene tu Mac: tus cuentas de Google, iCloud u Outlook. Lo que escribas aquí va a esas cuentas y de ahí a tu iPhone, con sus avisos.")
                    .foregroundStyle(.secondary)
                if store.wasDenied {
                    Text("El permiso está desactivado. Actívalo en Ajustes del Sistema › Privacidad y seguridad › Calendarios, en «AlvidiNote», con acceso completo.")
                    Button("Abrir Ajustes del Sistema") { CalendarStore.openPrivacySettings() }
                        .buttonStyle(.borderedProminent).tint(Theme.green).controlSize(.large)
                } else {
                    Button("Dar acceso a los calendarios") { store.requestAccess() }
                        .buttonStyle(.borderedProminent).tint(Theme.green).controlSize(.large)
                }
                Button("Añadir una cuenta en este Mac…") { CalendarStore.openInternetAccounts() }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(.horizontal, 48)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - «Hoy» en Inicio

/// Lo que hay hoy en el calendario (o el día que se elija en el mes pequeño), para la pantalla de Inicio.
struct TodayEvents: View {
    @EnvironmentObject var store: CalendarStore
    @EnvironmentObject var model: AppModel
    @State private var draft: EventDraft?
    @State private var day = Calendar.current.startOfDay(for: Date())

    var body: some View {
        let _ = store.revision
        let today = Calendar.current.startOfDay(for: Date())
        let events = store.events(on: day)
        if !store.hasAccess {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hoy").font(.headline).foregroundStyle(.secondary)
                    Text("Para ver aquí tus eventos, AlvidiNote necesita permiso para usar los calendarios de este Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if store.wasDenied {
                    Button("Abrir Ajustes del Sistema") { CalendarStore.openPrivacySettings() }
                } else {
                    Button("Dar acceso") { store.requestAccess() }.buttonStyle(.borderedProminent).tint(Theme.green)
                }
            }
        } else {
        // Con sitio, la lista y el mes van lado a lado; en una ventana estrecha, el mes baja debajo.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                column(events, today).frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
                mini
            }
            VStack(alignment: .leading, spacing: 14) {
                column(events, today).frame(maxWidth: .infinity, alignment: .leading)
                mini
            }
        }
        .sheet(item: $draft) { EventEditor(draft: $0).environmentObject(store) }
        .modifier(DeletePickedDialog())
        }
    }

    private var mini: some View {
        MiniMonth(selected: day) { day = $0 }
            .frame(width: 230)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
    }

    private func column(_ events: [CalEvent], _ today: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if day == today { Text("Hoy").font(.headline).foregroundStyle(.secondary).fixedSize() }
                Text(Fecha.capitalized(Fecha.dayLong.string(from: day))).font(day == today ? .callout : .headline)
                    .foregroundStyle(day == today ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Añadir") { draft = EventDraft(event: store.newEvent(on: day), isNew: true) }.buttonStyle(.borderless).fixedSize()
                Button("Ver calendario") { model.route = .calendar }.buttonStyle(.borderless).fixedSize()
            }
            if events.isEmpty {
                Text(day == today ? "No tienes nada hoy." : "Nada este día.").foregroundStyle(.tertiary).padding(.vertical, 4)
            }
            ForEach(events) { event in
                EventRow(event: event)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.green, lineWidth: store.isPicked(event) ? 1.5 : 0))
                    // Igual que en el Calendario: un clic lo señala, dos lo abren.
                    .onTapGesture { store.tap(event) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { if !store.openLinked(event) { draft = EventDraft(event: event, isNew: false) } })
                    .eventMenu(event, onEdit: { if !store.openLinked(event) { draft = EventDraft(event: event, isNew: false) } })
            }
        }
    }
}
