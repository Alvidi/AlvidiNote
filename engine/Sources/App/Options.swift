import SwiftUI
import AppKit

// MARK: - Opciones (barra lateral y ⌘,)

struct OptionsScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            AgentsOptions()
            DataOptions()
            BackupOptions()
            LicenseOptions()
        }
        .formStyle(.grouped)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .navigationTitle("Opciones")
    }
}

// MARK: Agentes (MCP)

/// Lo que hace falta para que Claude, ChatGPT o Codex entren al cuaderno por MCP.
enum Agents {
    enum Status { case connected, moved, off }

    static var exe: String { Bundle.main.executablePath ?? "/Applications/AlvidiNote.app/Contents/MacOS/AlvidiNote" }
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var claudeConfig: URL { home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }
    static var claudeCodeConfig: URL { home.appendingPathComponent(".claude.json") }
    static var codexConfig: URL { home.appendingPathComponent(".codex/config.toml") }


    // Claude para Mac y Claude Code guardan los servidores en un JSON: { "mcpServers": { "alvidinote": { "command": … } } }
    private static func jsonStatus(_ url: URL) -> Status {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let server = (obj["mcpServers"] as? [String: Any])?["alvidinote"] as? [String: Any] else { return .off }
        return (server["command"] as? String) == exe ? .connected : .moved
    }

    static var claude: Status { jsonStatus(claudeConfig) }
    static var claudeCode: Status { jsonStatus(claudeCodeConfig) }

    /// Añade (o quita) AlvidiNote en la configuración de Claude para Mac sin tocar el resto.
    static func setClaude(connected: Bool) -> String {
        let url = claudeConfig
        var config: [String: Any] = [:]
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "No he podido leer la configuración de Claude (\(url.path)). No la he tocado."
            }
            config = obj
            try? data.write(to: url.appendingPathExtension("copia"))
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        if connected { servers["alvidinote"] = ["command": exe, "args": ["mcp"]] as [String: Any] } else { servers.removeValue(forKey: "alvidinote") }
        config["mcpServers"] = servers
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: url, options: .atomic)
            return connected ? "Claude conectado." : "Claude desconectado."
        } catch {
            return "No se pudo guardar: \(error.localizedDescription)"
        }
    }

    // ChatGPT para Mac y Codex comparten ~/.codex/config.toml: una tabla [mcp_servers.alvidinote].
    private static let codexHeader = "[mcp_servers.alvidinote]"

    static var codex: Status {
        guard let text = try? String(contentsOf: codexConfig, encoding: .utf8), text.contains(codexHeader) else { return .off }
        return text.contains("command = \(tomlString(exe))") ? .connected : .moved
    }

    private static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Quita la tabla de AlvidiNote (hasta la siguiente tabla o el final) y deja el resto igual.
    private static func withoutCodexBlock(_ text: String) -> String {
        var out: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") {
                skipping = t == codexHeader || t.hasPrefix("[mcp_servers.alvidinote.")
            }
            if !skipping { out.append(line) }
        }
        return out.joined(separator: "\n")
    }

    static func setCodex(connected: Bool) -> String {
        let url = codexConfig
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !old.isEmpty { try? old.write(to: url.appendingPathExtension("copia"), atomically: true, encoding: .utf8) }
        var text = withoutCodexBlock(old)
        while text.hasSuffix("\n\n") { text.removeLast() }
        if connected {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += (text.isEmpty ? "" : "\n") + "\(codexHeader)\ncommand = \(tomlString(exe))\nargs = [\"mcp\"]\n"
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return connected ? "ChatGPT y Codex conectados." : "ChatGPT y Codex desconectados."
        } catch {
            return "No se pudo guardar: \(error.localizedDescription)"
        }
    }
}

struct AgentsOptions: View {
    @State private var claude = Agents.claude
    @State private var claudeCode = Agents.claudeCode
    @State private var codex = Agents.codex
    @State private var message = ""

    var body: some View {
        Section {
            agentRow("Claude", "La app de Claude de este Mac.", claude) { on in
                message = Agents.setClaude(connected: on)
                refresh()
            }
            agentRow("ChatGPT", "La app de ChatGPT de este Mac.", codex) { on in
                message = Agents.setCodex(connected: on)
                refresh()
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Theme.green) }
        } header: {
            Text("Conectar una IA")
        } footer: {
            Text("Después de conectar, cierra del todo esa app (⌘Q) y vuelve a abrirla.")
        }

        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Code")
                        Text("Pega este comando una vez en el Terminal.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusLabel(claudeCode)
                }
                copyRow("claude mcp add --scope user alvidinote -- \"\(Agents.exe)\" mcp")
            }
            agentRow("Codex", "Usa la misma conexión que ChatGPT: al conectar uno se conecta el otro.", codex) { on in
                message = Agents.setCodex(connected: on)
                refresh()
            }
        } header: {
            Text("Para programar")
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        claude = Agents.claude; claudeCode = Agents.claudeCode; codex = Agents.codex
    }

    private func agentRow(_ name: String, _ detail: String, _ status: Agents.Status, _ set: @escaping (Bool) -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(status == .moved ? "Apunta a una copia antigua de AlvidiNote: vuelve a conectar." : detail)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            statusLabel(status)
            switch status {
            case .connected: Button("Desconectar") { set(false) }
            case .moved: Button("Volver a conectar") { set(true) }.buttonStyle(.borderedProminent).tint(Theme.green)
            case .off: Button("Conectar") { set(true) }.buttonStyle(.borderedProminent).tint(Theme.green)
            }
        }
    }

    @ViewBuilder
    private func statusLabel(_ status: Agents.Status) -> some View {
        switch status {
        case .connected: Label("Conectado", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.green)
        case .moved: Label("Hay que reconectar", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.yellow)
        case .off: Text("Sin conectar").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func copyRow(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                message = "Copiado."
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).help("Copiar")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: Datos

struct DataOptions: View {
    @EnvironmentObject var model: AppModel
    @State private var message = ""
    var body: some View {
        Section("Dónde se guardan tus datos") {
            Text(model.store?.root.path ?? "Sin elegir").textSelection(.enabled).font(.callout)
            HStack {
                Button("Mostrar en el Finder") { if let r = model.store?.root { NSWorkspace.shared.activateFileViewerSelecting([r]) } }
                Button("Mostrar el diario") {
                    guard let r = model.store?.root else { return }
                    let file = r.appendingPathComponent(".diario/actividad.log")
                    if FileManager.default.fileExists(atPath: file.path) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    else { message = "Todavía no hay diario." }
                }
                .help("El registro de lo que se hace en la app (sin lo que escribes). Sirve para ver qué pasó cuando algo falla.")
                Button("Mover a otra carpeta…") {
                    guard let parent = pickFolder(prompt: "Mover aquí") else { return }
                    model.moveData(toParent: parent)
                    message = model.errorMessage == nil ? "Movido a \(model.store?.root.path ?? "")" : ""
                }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Theme.green) }
        }
    }
}

// MARK: Uso y licencia

/// Las condiciones de uso. Es el mismo texto que el archivo LICENSE del proyecto.
enum License {
    static let summary = "AlvidiNote es gratis: cualquiera puede usarla. No se puede vender, redistribuir ni publicar versiones modificadas sin permiso de su autor."
    static let text = """
AlvidiNote — Condiciones de uso

Copyright © 2026 Alvidi. Todos los derechos reservados.

1. Uso gratuito
Cualquier persona puede descargar, compilar y usar AlvidiNote sin pagar nada, para sus cosas personales o para su trabajo.

2. Lo que no se puede hacer sin permiso escrito del autor
- Venderla, alquilarla o cobrar por ella, sola o dentro de otro producto o servicio.
- Redistribuirla: repartir o publicar copias del programa o de su código, modificadas o no.
- Publicar programas derivados de ella o usar partes de su código en otros proyectos.
- Usar el nombre «AlvidiNote» o su logo para otro producto.

3. El código está a la vista
El código se publica para que se pueda ver cómo funciona y para que cada uno compile la app en su Mac. Que esté a la vista no da más derechos que los de este texto. Puedes hacer cambios para tu propio uso, siempre que no los repartas.

4. Tus datos son tuyos
Lo que escribes se guarda en tu ordenador. El autor no lo recibe ni puede verlo.

5. Sin garantía
AlvidiNote se ofrece tal cual, sin garantía de ningún tipo. El autor no responde de pérdidas de datos ni de otros daños derivados de su uso. Haz copias de tu carpeta de datos.

6. Pedir permiso
Para cualquier uso que no esté permitido aquí, escribe al autor: https://github.com/Alvidi

7. Cambios
Estas condiciones pueden cambiar en versiones futuras. A cada versión se le aplican las que la acompañan.
"""
}

struct LicenseOptions: View {
    @State private var showing = false
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    var body: some View {
        Section("Uso y licencia") {
            Text(License.summary).font(.callout)
            HStack {
                Button("Leer las condiciones") { showing = true }
                Spacer()
                if !version.isEmpty { Text("Versión \(version)").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .sheet(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    Text(License.text)
                        .font(.callout)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(24)
                }
                Divider()
                HStack {
                    Spacer()
                    Button("Cerrar") { showing = false }.keyboardShortcut(.defaultAction)
                }
                .padding(14)
            }
            .frame(width: 540, height: 520)
        }
    }
}
