import SwiftUI
import AppKit

// MARK: - Inicio

struct HomeScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let recent = model.pages.filter { !model.isHidden($0.id) }.sorted { $0.updated > $1.updated }.prefix(14)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Tu cuaderno").font(.system(size: 34, weight: .bold)).padding(.top, 48)
                Text("Todo lo que escribes aquí se guarda solo en este Mac.").foregroundStyle(.secondary).padding(.top, 4)
                HStack {
                    Button { model.createPage() } label: { Label("Nueva página", systemImage: "doc.badge.plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.green)
                    Button { model.createPage(database: true) } label: { Label("Nueva base de datos", systemImage: "tablecells") }
                    Button { model.createPage(budget: true) } label: { Label("Contabilidad", systemImage: "eurosign.circle") }
                }
                .controlSize(.large)
                .padding(.vertical, 24)
                Text("Editado hace poco").font(.headline).foregroundStyle(.secondary).padding(.bottom, 6)
                if recent.isEmpty {
                    Text("Crea tu primera página para empezar.").foregroundStyle(.tertiary)
                }
                ForEach(Array(recent)) { p in
                    Button { model.route = .page(p.id) } label: {
                        HStack(spacing: 12) {
                            PageIcon(meta: p, size: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.displayTitle)
                                let path = model.path(of: p.id).map(\.displayTitle).joined(separator: " › ")
                                if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                            }
                            Spacer()
                            Text(relativeDate(p.updated)).font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(.horizontal, 48)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Inicio")
    }
}

// MARK: - Archivo

struct ArchiveScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var toDelete: PageMeta?
    @State private var emptyAll = false

    var body: some View {
        let items = model.pages.filter { $0.archived && !model.isHidden($0.parent ?? "") }.sorted { $0.updated > $1.updated }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Archivo").font(.system(size: 34, weight: .bold))
                    Spacer()
                    if !items.isEmpty {
                        Button("Vaciar archivo…", role: .destructive) { emptyAll = true }
                    }
                }
                .padding(.top, 48)
                Text("Aquí va lo que eliminas. Puedes devolverlo a su sitio o borrarlo para siempre.")
                    .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 24)
                if items.isEmpty { Text("El archivo está vacío.").foregroundStyle(.tertiary) }
                ForEach(items) { p in
                    HStack(spacing: 12) {
                        PageIcon(meta: p, size: 16)
                        Button(p.displayTitle) { model.route = .page(p.id) }.buttonStyle(.plain)
                        Spacer()
                        Text(relativeDate(p.updated)).font(.caption).foregroundStyle(.tertiary)
                        Button("Restaurar") { model.setArchived(p.id, false) }
                        Button { toDelete = p } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                            .help("Eliminar para siempre")
                    }
                    .padding(.vertical, 8)
                    Divider()
                }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(.horizontal, 48)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Archivo")
        .confirmationDialog("¿Eliminar «\(toDelete?.displayTitle ?? "")» para siempre?",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("Eliminar para siempre", role: .destructive) { if let p = toDelete { model.deleteForever(p.id) }; toDelete = nil }
        } message: {
            Text("Se borrará con todo lo que tenga dentro y su historial. No se puede deshacer.")
        }
        .confirmationDialog("¿Vaciar el archivo?", isPresented: $emptyAll, titleVisibility: .visible) {
            Button("Eliminar todo para siempre", role: .destructive) { for p in items { model.deleteForever(p.id) } }
        } message: {
            Text("Se borrarán para siempre \(items.count) elementos con lo que tengan dentro. No se puede deshacer.")
        }
    }
}

// MARK: - Búsqueda (⌘K)

struct SearchSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [Store.Hit] = []
    @State private var selected = 0

    var body: some View {
        VStack(spacing: 0) {
            TextField("Busca en todas tus páginas", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(16)
                .onChange(of: query) { run() }
                .onSubmit { open(selected) }
                .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, results.count - 1)); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if query.isEmpty { Text("Recientes").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 8) }
                    ForEach(Array(results.enumerated()), id: \.element.id) { i, h in
                        Button { open(i) } label: {
                            HStack(alignment: .top, spacing: 10) {
                                PageIcon(meta: h.meta, size: 15)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.meta.displayTitle + (h.meta.archived ? "  · archivada" : "")).fontWeight(.medium)
                                    let path = model.path(of: h.meta.id).map(\.displayTitle).joined(separator: " › ")
                                    if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary) }
                                    if !h.snippet.isEmpty { Text(h.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(i == selected ? Theme.green.opacity(0.12) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if !query.isEmpty && hits.isEmpty {
                        Text("Nada coincide con «\(query)».").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 600, height: 420)
    }

    private var results: [Store.Hit] {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return hits }
        return model.pages.filter { !model.isHidden($0.id) }.sorted { $0.updated > $1.updated }.prefix(8).map { Store.Hit(meta: $0, snippet: "") }
    }

    private func run() {
        selected = 0
        hits = model.store?.search(query, limit: 30) ?? []
    }

    private func open(_ i: Int) {
        guard results.indices.contains(i) else { return }
        model.route = .page(results[i].meta.id)
        dismiss()
    }
}

// MARK: - Historial

struct HistorySheet: View {
    let pageId: String
    let onRestored: () -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?

    var body: some View {
        let versions = model.store?.history(pageId) ?? []
        VStack(spacing: 0) {
            HStack {
                Text("Historial").font(.headline)
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if versions.isEmpty {
                Text("Todavía no hay versiones anteriores. Se guarda una copia cuando editas, como mucho una cada 5 minutos.")
                    .foregroundStyle(.secondary).padding(30).frame(maxHeight: .infinity)
            } else {
                HSplitView {
                    List(versions, selection: $selected) { v in
                        Text(v.date.formatted(date: .abbreviated, time: .shortened)).tag(v.id)
                    }
                    .frame(minWidth: 180, maxWidth: 220)
                    VStack(alignment: .leading) {
                        if let sel = selected, let page = try? model.store?.version(pageId, sel) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text((page.meta.icon.map { $0 + " " } ?? "") + page.meta.displayTitle).font(.title2.bold())
                                    Text(page.content.isEmpty ? "(vacía)" : page.content).textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                            }
                            HStack {
                                Spacer()
                                Button("Restaurar esta versión") {
                                    _ = try? model.store?.restore(pageId, version: sel)
                                    onRestored()
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent).tint(Theme.green)
                            }
                            .padding()
                        } else {
                            Text("Elige una versión para verla.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
        .frame(width: 720, height: 480)
    }
}

// MARK: - Bienvenida (primera vez)

struct WelcomeScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var dataDir = AppSettings.defaultDataDir
    @State private var oldFolder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            Text("¿Dónde guardamos tus datos?").font(.system(size: 28, weight: .bold))
            Text("Ahí irán tus páginas, bases de datos, historial, archivo e imágenes. Por defecto, en la carpeta «data» junto al programa, para que todo quede en su sitio. Nada sale de este Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Image(systemName: "folder.fill").foregroundStyle(Theme.green)
                Text(dataDir.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Elegir otra…") { if let u = pickFolder(prompt: "Guardar aquí") { dataDir = AppSettings.dataFolder(for: u) } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            if Store.isDataFolder(dataDir) {
                Text("Esa carpeta ya tiene datos de AlvidiNote: se usarán tal cual.").font(.callout).foregroundStyle(Theme.green)
            }
            Text("Puedes cambiarla después en Ajustes. Si borras solo el icono de la app, tus datos se quedan.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()
            HStack {
                Toggle(isOn: Binding(get: { oldFolder != nil }, set: { on in
                    if on {
                        if let u = pickFolder(prompt: "Importar"), OldAlviNoteImporter.looksLikeOldFolder(u) { oldFolder = u }
                    } else { oldFolder = nil }
                })) {
                    Text("Importar mis notas del AlviNote antiguo")
                }
                if let oldFolder { Text(oldFolder.lastPathComponent).foregroundStyle(.secondary) }
            }

            HStack {
                Spacer()
                Button("Empezar") { start() }
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(40)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func start() {
        model.open(dataDir)
        if let oldFolder, let store = model.store, store.list().isEmpty {
            model.perform { _ = try OldAlviNoteImporter.run(from: oldFolder, into: store) }
        }
    }
}

func pickFolder(prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}

// MARK: - Ajustes (⌘,)

struct SettingsScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            DataSettings().tabItem { Label("Datos", systemImage: "folder") }
            MCPSettings().tabItem { Label("IA (MCP)", systemImage: "sparkles") }
        }
        .frame(width: 600, height: 440)
    }
}

struct DataSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var message = ""
    var body: some View {
        Form {
            Section("Dónde se guardan tus datos") {
                Text(model.store?.root.path ?? "Sin elegir").textSelection(.enabled).font(.callout)
                HStack {
                    Button("Mostrar en el Finder") { if let r = model.store?.root { NSWorkspace.shared.activateFileViewerSelecting([r]) } }
                    Button("Mover a otra carpeta…") {
                        guard let parent = pickFolder(prompt: "Mover aquí") else { return }
                        model.moveData(toParent: parent)
                        message = model.errorMessage == nil ? "Movido a \(model.store?.root.path ?? "")" : ""
                    }
                    Button("Usar otra carpeta existente…") {
                        guard let u = pickFolder(prompt: "Usar") else { return }
                        model.open(AppSettings.dataFolder(for: u))
                    }
                }
                Text("Cada página es un archivo Markdown dentro de «paginas». El historial y las imágenes están al lado. Git ignora esta carpeta, así que no se sube a GitHub aunque esté dentro de un proyecto.")
                    .font(.caption).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).font(.caption) }
            }
            Section("AlviNote antiguo") {
                Button("Importar notas desde una carpeta «Guardados»…") {
                    guard let u = pickFolder(prompt: "Importar"), let store = model.store else { return }
                    guard OldAlviNoteImporter.looksLikeOldFolder(u) else { message = "Esa carpeta no parece del AlviNote antiguo."; return }
                    var n = 0
                    model.perform { n = try OldAlviNoteImporter.run(from: u, into: store) }
                    message = "Importadas \(n) páginas."
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct MCPSettings: View {
    @State private var message = ""
    private var exe: String { Bundle.main.executablePath ?? "/Applications/AlvidiNote.app/Contents/MacOS/AlvidiNote" }

    var body: some View {
        Form {
            Section {
                Text("Con MCP, Claude o ChatGPT pueden buscar, leer y escribir en tu cuaderno con respuestas cortas en Markdown, gastando pocos tokens. Nunca borran nada: como mucho archivan. Lo que lean viaja a la IA como parte de la conversación.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Claude para Mac") {
                Button("Conectar con Claude automáticamente") { message = connectClaudeDesktop() }
                    .buttonStyle(.borderedProminent).tint(Theme.green)
                if !message.isEmpty { Text(message).font(.caption) }
            }
            Section("Claude Code, Codex u otros (Terminal)") {
                copyRow("claude mcp add alvidinote -- \"\(exe)\" mcp")
                copyRow("codex mcp add alvidinote -- \"\(exe)\" mcp")
                Text("ChatGPT en la web solo se conecta a servidores públicos en internet. Por eso AlvidiNote no abre ninguno: tus datos no salen del Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func copyRow(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            Spacer()
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).help("Copiar")
        }
    }

    /// Añade AlvidiNote a la configuración de Claude para Mac sin tocar el resto.
    private func connectClaudeDesktop() -> String {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        var config: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "No he podido leer la configuración de Claude (\(url.path)). No la he tocado."
            }
            config = obj
            try? data.write(to: url.appendingPathExtension("copia"))
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers["alvidinote"] = ["command": exe, "args": ["mcp"]] as [String: Any]
        config["mcpServers"] = servers
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: url, options: .atomic)
            return "Hecho. Cierra y vuelve a abrir Claude para Mac: verás «alvidinote» entre las herramientas."
        } catch {
            return "No se pudo guardar: \(error.localizedDescription)"
        }
    }
}
