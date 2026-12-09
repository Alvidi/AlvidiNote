import SwiftUI
import AppKit
import EventKit
import UniformTypeIdentifiers

// MARK: - Crear y editar eventos

struct EventDraft: Identifiable {
    let id = UUID()
    var event: CalEvent
    let isNew: Bool
    /// Cómo estaba al abrirlo, para saber qué se cambió.
    let original: CalEvent

    init(event: CalEvent, isNew: Bool) {
        self.event = event
        self.isNew = isNew
        self.original = event
    }
}

extension Locale {
    /// Para los campos de fecha: día y mes siempre con dos cifras (09/03/2027), que el formato español deja en «9/ 3/2027».
    static let padded = Locale(identifier: "en_GB")
}

struct EventEditor: View {
    @EnvironmentObject var store: CalendarStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: EventDraft
    @State private var confirmDelete = false
    @State private var askSaveScope = false
    /// Un evento de varios días: junto (una barra) o partido en eventos sueltos.
    @State private var splitDays = false
    @State private var askDeleteScope = false

    /// Es una repetición de una serie: hay que preguntar si el cambio es para una o para las siguientes también.
    private var isOccurrence: Bool { !draft.isNew && draft.original.isSeries }
    /// Los calendarios suscritos o de solo lectura no se pueden cambiar.
    private var editable: Bool { draft.isNew || (store.tag(draft.original.tag)?.editable ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Título del evento", text: $draft.event.title)
                .textFieldStyle(.plain).font(.title2.weight(.semibold))
            Divider()
            Form {
                Toggle("Todo el día", isOn: $draft.event.allDay)
                DatePicker("Empieza", selection: $draft.event.start, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                    .environment(\.locale, Locale.padded)
                DatePicker("Termina", selection: $draft.event.end, displayedComponents: draft.event.allDay ? [.date] : [.date, .hourAndMinute])
                    .environment(\.locale, Locale.padded)
                Picker("Calendario", selection: $draft.event.tag) {
                    ForEach(store.accounts, id: \.title) { account in
                        Section(account.title) {
                            ForEach(account.tags.filter { $0.editable || $0.id == draft.event.tag }) { t in
                                Text(t.name).tag(String?.some(t.id))
                            }
                        }
                    }
                }
                Picker("Aviso", selection: $draft.event.alert) {
                    Text("Sin aviso").tag(Int?.none)
                    Text("A la hora").tag(Int?.some(0))
                    Text("5 minutos antes").tag(Int?.some(5))
                    Text("10 minutos antes").tag(Int?.some(10))
                    Text("15 minutos antes").tag(Int?.some(15))
                    Text("30 minutos antes").tag(Int?.some(30))
                    Text("1 hora antes").tag(Int?.some(60))
                    Text("1 día antes").tag(Int?.some(1440))
                    if let other = draft.original.alert, ![0, 5, 10, 15, 30, 60, 1440].contains(other) {
                        Text("\(other) minutos antes").tag(Int?.some(other))
                    }
                }
                if severalDays {
                    Picker("Varios días", selection: $splitDays) {
                        Text("Todo junto, en una barra").tag(false)
                        Text("Partido: un evento por día").tag(true)
                    }
                    .help("Junto es un solo evento: si lo quitas, se quita entero. Partido son eventos sueltos: puedes quitar un día y dejar los demás.")
                }
                Picker("Repetir", selection: $draft.event.repeatRule) {
                    Text("No se repite").tag(String?.none)
                    Text("Cada día").tag(String?.some("dia"))
                    Text("Cada semana").tag(String?.some("semana"))
                    Text("Cada mes").tag(String?.some("mes"))
                    Text("Cada año").tag(String?.some("año"))
                }
                if draft.event.repeatRule != nil {
                    Toggle("Tiene fecha final", isOn: Binding(
                        get: { draft.event.repeatUntil != nil },
                        set: { draft.event.repeatUntil = $0 ? (Calendar.current.date(byAdding: .month, value: 3, to: draft.event.start) ?? draft.event.start) : nil }))
                    if draft.event.repeatUntil != nil {
                        DatePicker("Se repite hasta", selection: Binding(
                            get: { draft.event.repeatUntil ?? draft.event.start },
                            set: { draft.event.repeatUntil = $0 }), displayedComponents: [.date])
                            .environment(\.locale, Locale.padded)
                    }
                }
                TextField("Lugar", text: $draft.event.place)
                TextField("Notas", text: $draft.event.notes, axis: .vertical).lineLimit(3...6)
            }
            .disabled(!editable)
            if !editable {
                Text("Este calendario es de solo lectura: el evento no se puede cambiar desde aquí.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if !draft.isNew && editable {
                    Button("Eliminar", role: .destructive) {
                        if isOccurrence { askDeleteScope = true } else { confirmDelete = true }
                    }
                }
                Spacer()
                Button(editable ? "Cancelar" : "Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
                if editable {
                    Button("Guardar") {
                        if isOccurrence { askSaveScope = true } else { save(future: false) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: draft.event.start) { old, new in
            // Al mover el inicio, el final se mueve con él para conservar la duración.
            draft.event.end = new.addingTimeInterval(max(0, draft.event.end.timeIntervalSince(old)))
        }
        .confirmationDialog("¿Eliminar «\(draft.event.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar el evento", role: .destructive) { store.delete(draft.original); dismiss() }
        } message: {
            Text("Se borra también de tu cuenta (Google, iCloud…) y del iPhone.")
        }
        .confirmationDialog("Este evento se repite", isPresented: $askSaveScope, titleVisibility: .visible) {
            Button("Solo este evento") { save(future: false) }
            Button("Este y los siguientes") { save(future: true) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("¿El cambio es solo para este día o también para las repeticiones que vienen después?")
        }
        .confirmationDialog("Este evento se repite", isPresented: $askDeleteScope, titleVisibility: .visible) {
            Button("Eliminar solo este", role: .destructive) { store.delete(draft.original); dismiss() }
            Button("Eliminar este y los siguientes", role: .destructive) { store.delete(draft.original, future: true); dismiss() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private var severalDays: Bool { draft.event.repeatRule == nil && store.daysCovered(by: draft.event).count > 1 }

    private func save(future: Bool) {
        if splitDays, severalDays {
            if store.split(draft.event) { dismiss() }
        } else if store.save(draft.event, original: draft.isNew ? nil : draft.original, future: future) { dismiss() }
    }
}
