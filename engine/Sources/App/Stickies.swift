import SwiftUI

// MARK: - Notas rápidas: los pósits de Inicio

struct StickyNote: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var text: String = ""
    var color: String = "amarillo"
}

/// Una nota tirada: espera en el Archivo hasta que se restaura o se borra para siempre.
struct ArchivedSticky: Identifiable, Codable, Equatable {
    var note: StickyNote
    var date: String
    var id: String { note.id }
}

@MainActor
final class StickyStore: ObservableObject {
    private(set) var archived: [ArchivedSticky] = []
    private var archiveFile: URL? { root?.appendingPathComponent("notas-archivo.json") }

    private func saveArchive() {
        guard let archiveFile else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(archived).write(to: archiveFile, options: .atomic)
    }

    /// Devuelve una nota del Archivo a su sitio.
    func restore(_ id: String) {
        guard let i = archived.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        notes.insert(archived.remove(at: i).note, at: 0)
        Journal.log("Notas rápidas: restaura una nota del Archivo")
        saveNow()
        saveArchive()
    }

    func purge(_ id: String) {
        objectWillChange.send()
        archived.removeAll { $0.id == id }
        saveArchive()
    }

    func purgeAll() {
        objectWillChange.send()
        archived = []
        saveArchive()
    }

    /// No es @Published a propósito: escribir en una nota no debe repintar las demás ni el resto de Inicio.
    /// Se avisa a mano solo cuando cambia qué notas hay o su color.
    private(set) var notes: [StickyNote] = []
    /// La nota recién creada, para poner ahí el cursor.
    @Published var focus: String?
    private var root: URL?
    private var saveWork: DispatchWorkItem?

    static let colors = ["amarillo", "rosa", "verde", "azul"]
    static func color(_ name: String) -> Color {
        switch name {
        case "rosa": return Color(red: 1.0, green: 0.72, blue: 0.80)
        case "verde": return Color(red: 0.72, green: 0.90, blue: 0.66)
        case "azul": return Color(red: 0.68, green: 0.84, blue: 1.0)
        default: return Color(red: 1.0, green: 0.88, blue: 0.45)
        }
    }

    private var file: URL? { root?.appendingPathComponent("notas.json") }

    /// La de la ventana abierta, para guardar lo pendiente al cerrar la app.
    static weak var current: StickyStore?

    /// Al cerrar la app: si quedaba algo por guardar (se guarda medio segundo después de escribir), se guarda ya.
    func flushPending() { if saveWork != nil { saveNow() } }

    func load(root: URL?) {
        saveNow()
        Self.current = self
        self.root = root
        archived = archiveFile.flatMap { Unreadable.load([ArchivedSticky].self, from: $0, what: "el archivo de notas rápidas") } ?? []
        guard let file, let saved = Unreadable.load([StickyNote].self, from: file, what: "las notas rápidas") else { objectWillChange.send(); notes = []; return }
        objectWillChange.send()
        notes = saved
    }

    private func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(notes).write(to: file, options: .atomic)
    }

    /// Al escribir se guarda con un poco de retardo, para no escribir en disco a cada tecla.
    private func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.saveNow() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func add() {
        let note = StickyNote()
        objectWillChange.send()
        notes.insert(note, at: 0)
        focus = note.id
        saveNow()
    }

    /// Una nota creada por un agente: aparece la primera, sin robar el cursor.
    func agentAdd(text: String, color: String?) -> StickyNote {
        var note = StickyNote()
        note.text = text
        if let color { note.color = color }
        objectWillChange.send()
        notes.insert(note, at: 0)
        saveNow()
        return note
    }

    /// Cuántas veces ha cambiado una nota desde fuera: su tarjeta se vuelve a montar para enseñar el texto nuevo.
    private var stamps: [String: Int] = [:]
    func stamp(_ id: String) -> Int { stamps[id] ?? 0 }

    /// Un agente cambia el texto o el color de una nota. Devuelve si existía.
    func agentUpdate(id: String, text: String?, color: String?) -> Bool {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return false }
        objectWillChange.send()
        if let text { notes[i].text = text }
        if let color { notes[i].color = color }
        stamps[id, default: 0] += 1
        saveNow()
        return true
    }

    func setText(_ id: String, _ text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        notes[i].text = text
        saveSoon()
    }

    func setColor(_ id: String, _ color: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        notes[i].color = color
        saveNow()
    }

    /// Nada se borra de golpe: la nota va al Archivo (una nota en blanco no, que no hay nada que guardar).
    func delete(_ id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        let note = notes.remove(at: i)
        Journal.log("Notas rápidas: tira una nota" + (note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? " en blanco" : " (va al Archivo)"))
        if !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            archived.insert(ArchivedSticky(note: note, date: nowISO()), at: 0)
            saveArchive()
        }
        saveNow()
    }
}

/// El bloque de Inicio con las notas. Sin notas se queda en una sola línea: el nombre y «Nueva».
struct HomeStickies: View {
    @EnvironmentObject var store: StickyStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Notas rápidas").font(.headline).foregroundStyle(.secondary)
                Spacer()
                Button { store.add() } label: { Label("Nueva", systemImage: "plus") }.buttonStyle(.borderless)
            }
            if !store.notes.isEmpty {
                AdaptiveGrid(minimum: 170, spacing: 12) {
                    ForEach(store.notes) { note in StickyCard(note: note).id(note.id + "#\(store.stamp(note.id))") }
                }
            }
        }
        .homeBlock()
    }
}

private struct StickyCard: View {
    let note: StickyNote
    var height: CGFloat = 130
    @EnvironmentObject var store: StickyStore
    @State private var text = ""
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.callout)
            .scrollContentBackground(.hidden)
            // Sin barra de desplazamiento: con ratón, macOS la deja fija y se ve como una franja blanca sobre el papel.
            .scrollIndicators(.never)
            .focused($focused)
            .padding(.horizontal, 6).padding(.top, 20).padding(.bottom, 6)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6).fill(StickyStore.color(note.color)))
            // Sin sombra difuminada: una sombra por pieza obliga a recalcularla en cada fotograma al deslizar.
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black.opacity(0.18)))
            // El papel es claro siempre: el texto y el cursor van en oscuro aunque la app esté en modo oscuro.
            .environment(\.colorScheme, .light)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 5) {
                    ForEach(StickyStore.colors, id: \.self) { name in
                        Button { store.setColor(note.id, name) } label: {
                            Circle().fill(StickyStore.color(name)).frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.3)))
                                .frame(width: 16, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Button { store.delete(note.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.black.opacity(0.65))
                            .frame(width: 20, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Archivar la nota")
                }
                .padding(.trailing, 3).padding(.top, 2)
                .opacity(hover ? 1 : 0)
            }
            .onHover { hover = $0 }
            .onAppear {
                text = note.text
                if store.focus == note.id { focused = true; store.focus = nil }
            }
            .onChange(of: text) { _, new in store.setText(note.id, new) }
            .onChange(of: note.text) { _, new in if new != text { text = new } }
    }
}

/// La pantalla de Notas rápidas (la de la barra lateral): todas las notas, con sitio de sobra.
struct StickiesScreen: View {
    @EnvironmentObject var store: StickyStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Notas rápidas").font(.system(size: 34, weight: .bold))
                    Spacer()
                    Button { store.add() } label: { Label("Nueva nota", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.green)
                }
                .padding(.top, 48)
                Text("Para apuntar algo al vuelo y tirarlo cuando ya no haga falta. Lo que tiras va al Archivo.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 24)
                if store.notes.isEmpty {
                    Text("No hay ninguna nota. Pulsa «Nueva nota» para crear la primera.").foregroundStyle(.tertiary)
                }
                AdaptiveGrid(minimum: 200, spacing: 14) {
                    ForEach(store.notes) { note in StickyCard(note: note, height: 180).id(note.id + "#\(store.stamp(note.id))") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Notas rápidas")
    }
}
