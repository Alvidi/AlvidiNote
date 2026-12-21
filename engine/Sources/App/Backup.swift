import SwiftUI
import Security

// MARK: - Copia de seguridad de la carpeta de datos
//
// Una copia al día, cada una en su archivo con la fecha en el nombre (nunca se pisa la anterior). Las antiguas se
// van aclarando solas. La carpeta la elige el usuario: si es de iCloud Drive, Google Drive o Dropbox, es el programa
// de esa nube el que la sube; AlvidiNote no se conecta a ninguna cuenta.

struct BackupFile: Identifiable, Hashable {
    let url: URL
    /// El día de la copia («2026-12-06»), sacado del nombre.
    let day: String
    let date: Date
    let size: Int
    var id: String { url.path }
    var encrypted: Bool { url.pathExtension == "dmg" }
}

/// La contraseña de las copias cifradas vive en el llavero del Mac, no en los datos.
enum BackupKeychain {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "AlvidiNote copia de seguridad",
                                               kSecAttrAccount as String: "copias"]
    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    @discardableResult
    static func save(_ password: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

@MainActor
final class BackupCenter: ObservableObject {
    static let shared = BackupCenter()

    @Published private(set) var files: [BackupFile] = []
    @Published private(set) var busy = false
    /// Lo último que pasó, para Opciones.
    @Published var message = ""
    /// Algo va mal y las copias no se están haciendo: se avisa también en Inicio.
    @Published private(set) var problem: String?

    private var root: URL?
    private var timer: Timer?
    private static let prefix = "AlvidiNote "

    // MARK: Ajustes

    var folder: URL? {
        if let chosen = AppSettings.backupDir { return chosen }
        return root.map { $0.deletingLastPathComponent().appendingPathComponent("copias de seguridad", isDirectory: true) }
    }

    static var iCloudFolder: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: drive.path) ? drive.appendingPathComponent("AlvidiNote copias", isDirectory: true) : nil
    }

    func start(root: URL?) {
        self.root = root
        timer?.invalidate()
        guard root != nil else { return }
        if let note = AppSettings.backupNote { message = note; AppSettings.backupNote = nil }
        reload()
        // La primera comprobación espera un poco, para no estorbar al arrancar. Luego, cada media hora.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { Task { @MainActor in await BackupCenter.shared.autoCheck() } }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            Task { @MainActor in await BackupCenter.shared.autoCheck() }
        }
    }

    // MARK: Lista

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static let timeFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH.mm.ss"; return f
    }()

    func reload() {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { files = []; return }
        files = names.compactMap { url -> BackupFile? in
            let name = url.lastPathComponent
            guard name.hasPrefix(Self.prefix), ["zip", "dmg"].contains(url.pathExtension), !name.contains(".parcial") else { return nil }
            let day = String(name.dropFirst(Self.prefix.count).prefix(10))
            guard Self.dayFormat.date(from: day) != nil else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return BackupFile(url: url, day: day, date: values?.contentModificationDate ?? Self.dayFormat.date(from: day)!, size: values?.fileSize ?? 0)
        }
        .sorted { ($0.day, $0.date) > ($1.day, $1.date) }
    }

    // MARK: Hacer una copia

    /// La copia del día, si toca: no hay ninguna de hoy y algo ha cambiado desde la última.
    func autoCheck() async {
        guard AppSettings.backupOn, let root, !busy else { return }
        reload()
        let today = Self.dayFormat.string(from: Date())
        if files.contains(where: { $0.day == today }) { return }
        if let last = files.first?.date {
            let changed = await Task.detached(priority: .utility) { Self.latestChange(in: root) }.value
            if changed <= last { return }
        }
        await make(extra: false)
    }

    /// Cuándo se tocó por última vez algo de los datos.
    nonisolated private static func latestChange(in root: URL) -> Date {
        var latest = Date.distantPast
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return latest }
        for case let url as URL in walker {
            if url.lastPathComponent == ".agentes" { walker.skipDescendants(); continue }
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
                  let date = values.contentModificationDate else { continue }
            if date > latest { latest = date }
        }
        return latest
    }

    nonisolated private static func run(_ tool: String, _ args: [String], input: String? = nil) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe(), inPipe = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = inPipe
        do { try process.run() } catch { return (false, error.localizedDescription) }
        if let input { inPipe.fileHandleForWriting.write(Data(input.utf8)) }
        try? inPipe.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
    }

    /// Hace una copia ahora. `extra`: además de la del día (a mano, o antes de algo delicado).
    @discardableResult
    func make(extra: Bool) async -> Bool {
        guard let root, let folder, !busy else { return false }
        let encrypt = AppSettings.backupEncrypt
        let password = encrypt ? BackupKeychain.read() : nil
        if encrypt && (password ?? "").isEmpty {
            fail("Las copias van cifradas pero no hay contraseña guardada. Ponla en Opciones › Copia de seguridad.")
            return false
        }
        busy = true
        defer { busy = false }
        let now = Date()
        let ext = encrypt ? "dmg" : "zip"
        var name = Self.prefix + Self.dayFormat.string(from: now)
        if extra || FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + "." + ext).path) {
            name += " " + Self.timeFormat.string(from: now)
        }
        let target = folder.appendingPathComponent(name + "." + ext)
        let partial = folder.appendingPathComponent(name + ".parcial." + ext)
        let result: (ok: Bool, output: String) = await Task.detached(priority: .utility) {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { return (false, "No se puede usar la carpeta \(folder.path): \(error.localizedDescription)") }
            try? FileManager.default.removeItem(at: partial)
            let made: (ok: Bool, output: String)
            if let password {
                made = Self.run("/usr/bin/hdiutil", ["create", "-srcfolder", root.path, "-volname", "AlvidiNote copia", "-format", "UDZO",
                                                     "-encryption", "AES-256", "-stdinpass", "-ov", partial.path], input: password)
            } else {
                made = Self.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, partial.path])
            }
            guard made.ok, FileManager.default.fileExists(atPath: partial.path) else {
                try? FileManager.default.removeItem(at: partial)
                return (false, made.output)
            }
            do { try FileManager.default.moveItem(at: partial, to: target) } catch { return (false, error.localizedDescription) }
            return (true, "")
        }.value
        guard result.ok else {
            fail("No se ha podido hacer la copia de seguridad. " + String(result.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
            return false
        }
        problem = nil
        reload()
        prune()
        let size = files.first { $0.url == target }?.size ?? 0
        message = "Copia hecha: \(target.lastPathComponent) (\(Self.sizeText(size)))."
        Journal.log("Copia de seguridad: " + message)
        return true
    }

    /// Antes de borrar algo para siempre: una copia de todo, aunque las copias diarias estén apagadas. Si ya había una
    /// en marcha, se espera a que acabe. Devuelve si se ha hecho. La copia de pruebas no hace copias: ahí se deja borrar.
    func copyBeforeDeleting() async -> Bool {
        if TestMode.on { return true }
        var waited = 0
        while busy, waited < 600 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        return await make(extra: true)
    }

    private func fail(_ text: String) {
        problem = text
        message = text
        Journal.log("Copia de seguridad: ERROR: " + text)
        FileHandle.standardError.write(Data(("COPIA: " + text + "\n").utf8))
    }

    static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: Aclarar las antiguas

    /// Se quedan las de los últimos 14 días; las más viejas se borran, para que no se acumulen.
    /// La más reciente no se borra nunca, aunque sea vieja: siempre queda al menos una copia.
    private func prune() {
        let calendar = Calendar(identifier: .iso8601)
        let today = calendar.startOfDay(for: Date())
        var removed = 0
        for file in files.dropFirst() {
            guard let day = Self.dayFormat.date(from: file.day) else { continue }
            let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            guard age > 14 else { continue }
            if (try? FileManager.default.removeItem(at: file.url)) != nil { removed += 1 }
        }
        if removed > 0 { Journal.log("Copia de seguridad: se borran \(removed) copia(s) de más de 14 días") }
        reload()
    }

    // MARK: Restaurar

    /// Devuelve los datos a como estaban en una copia. Antes guarda cómo están ahora; la carpeta actual no se borra,
    /// se queda al lado con otro nombre. Al terminar, la app se vuelve a abrir.
    func restore(_ file: BackupFile, model: AppModel) async {
        guard let root, !busy else { return }
        let password = file.encrypted ? BackupKeychain.read() : nil
        if file.encrypted && (password ?? "").isEmpty { fail("Esa copia está cifrada y no hay contraseña guardada en este Mac. Ponla en Opciones."); return }
        if AppSettings.backupOn, !(await make(extra: true)) { return }
        // Todo lo que estuviera a medio guardar se escribe antes de cambiar la carpeta.
        model.route = .home
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        busy = true
        let stamp = Self.dayFormat.string(from: Date()) + " " + Self.timeFormat.string(from: Date())
        let parent = root.deletingLastPathComponent()
        let work = parent.appendingPathComponent(".restaurando " + stamp, isDirectory: true)
        let kept = parent.appendingPathComponent(root.lastPathComponent + " antes de restaurar " + stamp, isDirectory: true)
        let result: (ok: Bool, output: String) = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { return (false, error.localizedDescription) }
            var restored: URL?
            if let password {
                let mount = work.appendingPathComponent("montaje", isDirectory: true)
                try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
                let attached = Self.run("/usr/bin/hdiutil", ["attach", file.url.path, "-stdinpass", "-nobrowse", "-readonly", "-mountpoint", mount.path], input: password)
                guard attached.ok else { return (false, "No se ha podido abrir la copia cifrada (¿contraseña distinta?). " + attached.output) }
                let target = work.appendingPathComponent("datos", isDirectory: true)
                let copied = Self.run("/usr/bin/ditto", [mount.path, target.path])
                _ = Self.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                guard copied.ok else { return (false, copied.output) }
                restored = target
            } else {
                let unpacked = Self.run("/usr/bin/ditto", ["-x", "-k", file.url.path, work.path])
                guard unpacked.ok else { return (false, unpacked.output) }
                restored = (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil))?.first { Store.isDataFolder($0) }
            }
            guard let fresh = restored, Store.isDataFolder(fresh) else { return (false, "La copia no contiene datos de AlvidiNote.") }
            do {
                try fm.moveItem(at: root, to: kept)
                try fm.moveItem(at: fresh, to: root)
            } catch { return (false, error.localizedDescription) }
            try? fm.removeItem(at: work)
            return (true, "")
        }.value
        busy = false
        guard result.ok else {
            try? FileManager.default.removeItem(at: work)
            fail("No se ha podido restaurar. Tus datos siguen como estaban. " + String(result.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
            return
        }
        AppSettings.backupNote = "Restaurada la copia del \(file.day). Lo que había antes está en «\(kept.lastPathComponent)», junto a tus datos."
        // Se vuelve a abrir limpia, sin dar tiempo a que nada de la sesión anterior se escriba encima.
        _ = Self.run("/usr/bin/open", ["-n", Bundle.main.bundleURL.path])
        exit(0)
    }
}

// MARK: - Opciones

struct BackupOptions: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var center = BackupCenter.shared
    @State private var on = AppSettings.backupOn
    @State private var encrypt = AppSettings.backupEncrypt
    @State private var askPassword = false
    @State private var showList = false
    @State private var first = ""
    @State private var second = ""

    private static let dateText: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "d 'de' MMMM, HH:mm"; return f
    }()

    var body: some View {
        Section {
            Toggle("Hacer una copia cada día", isOn: $on)
                .onChange(of: on) { _, new in AppSettings.backupOn = new; if new { Task { await center.autoCheck() } } }
            VStack(alignment: .leading, spacing: 6) {
                Text("Dónde se guardan").font(.callout)
                Text(center.folder?.path ?? "—").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("Elegir carpeta…") {
                        guard let chosen = pickFolder(prompt: "Guardar las copias aquí") else { return }
                        setFolder(chosen)
                    }
                    if let cloud = BackupCenter.iCloudFolder {
                        Button("Usar iCloud Drive") { setFolder(cloud) }
                    }
                    Button("Mostrar en el Finder") {
                        guard let folder = center.folder else { return }
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                }
            }
            Toggle("Cifrar las copias con contraseña", isOn: Binding(get: { encrypt }, set: { new in
                if new, (BackupKeychain.read() ?? "").isEmpty { first = ""; second = ""; askPassword = true }
                else { encrypt = new; AppSettings.backupEncrypt = new }
            }))
            if encrypt {
                Button("Cambiar la contraseña…") { first = ""; second = ""; askPassword = true }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if let last = center.files.first {
                        Text("Última copia: \(Self.dateText.string(from: last.date))")
                        Text("\(center.files.count) copias guardadas · la última ocupa \(BackupCenter.sizeText(last.size))").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Todavía no hay ninguna copia.")
                    }
                }
                Spacer()
                if center.busy { ProgressView().controlSize(.small) }
                Button("Hacer copia ahora") { Task { await center.make(extra: true) } }.disabled(center.busy)
                Button("Restaurar una copia…") { center.reload(); showList = true }.disabled(center.busy || center.files.isEmpty)
            }
            if !center.message.isEmpty {
                Text(center.message).font(.callout).foregroundStyle(center.problem == nil ? Theme.green : Theme.yellow).textSelection(.enabled)
            }
        } header: {
            Text("Copia de seguridad")
        } footer: {
            Text("Cada copia es un archivo con su fecha; no se pisan. Se guardan las de los últimos 14 días; las más viejas se borran solas. Si eliges una carpeta de iCloud Drive, Google Drive o Dropbox, la copia sube a esa nube: en ese caso conviene cifrarla. Si pierdes la contraseña, las copias cifradas no se pueden abrir.")
        }
        .onAppear { center.reload() }
        .sheet(isPresented: $askPassword) { passwordSheet }
        .sheet(isPresented: $showList) { BackupList(show: $showList).environmentObject(model) }
    }

    private func setFolder(_ url: URL) {
        AppSettings.backupDir = url
        center.reload()
        center.message = "Las copias nuevas irán a \(url.path). Las que ya había siguen en su carpeta anterior."
        if on { Task { await center.autoCheck() } }
    }

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Contraseña de las copias").font(.headline)
            Text("Se guarda en el llavero de este Mac para que las copias se hagan solas. Apúntala también en otro sitio: sin ella, una copia cifrada no se puede abrir.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Contraseña", text: $first)
            SecureField("Repítela", text: $second)
            HStack {
                Spacer()
                Button("Cancelar") { askPassword = false }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    if BackupKeychain.save(first) {
                        encrypt = true; AppSettings.backupEncrypt = true
                        center.message = "Contraseña guardada. Las copias nuevas irán cifradas."
                    } else {
                        center.message = "No se ha podido guardar la contraseña en el llavero."
                    }
                    askPassword = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(first.count < 4 || first != second)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

private struct BackupList: View {
    @Binding var show: Bool
    @EnvironmentObject var model: AppModel
    @ObservedObject private var center = BackupCenter.shared
    @State private var chosen: BackupFile?

    private static let dateText: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "EEEE d 'de' MMMM 'de' yyyy, HH:mm"; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Restaurar una copia").font(.headline).padding(16)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(center.files) { file in
                        HStack {
                            Image(systemName: file.encrypted ? "lock.fill" : "archivebox").foregroundStyle(.secondary).frame(width: 18)
                            Text(Self.dateText.string(from: file.date).capitalized(with: Locale(identifier: "es_ES")))
                            Spacer()
                            Text(BackupCenter.sizeText(file.size)).font(.caption).foregroundStyle(.secondary)
                            Button("Restaurar") { chosen = file }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            HStack {
                if center.busy { ProgressView().controlSize(.small); Text("Trabajando…").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("Cerrar") { show = false }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(width: 560, height: 420)
        .confirmationDialog("¿Restaurar la copia del \(chosen?.day ?? "")?",
                            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible) {
            Button("Restaurar") { if let file = chosen { Task { await center.restore(file, model: model) } }; chosen = nil }
        } message: {
            Text("Tus datos volverán a como estaban ese día. Antes se guarda una copia de cómo están ahora, y la carpeta actual se queda al lado con otro nombre. La app se cerrará y se volverá a abrir.")
        }
    }
}

/// El aviso de Inicio cuando las copias no se están haciendo.
struct BackupWarning: View {
    @ObservedObject private var center = BackupCenter.shared
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let problem = center.problem {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.yellow)
                Text(problem).font(.callout).lineLimit(2)
                Spacer()
                Button("Ver en Opciones") { model.route = .settings }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.yellow.opacity(0.12)))
            .padding(.top, 14)
        }
    }
}
