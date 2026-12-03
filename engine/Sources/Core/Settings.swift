import Foundation

/// Ajustes de la instalación (dónde están tus datos). Viven fuera de los datos y del programa,
/// en ~/Library/Application Support/AlvidiNote/ajustes.json, para que la app y el MCP los compartan.
enum AppSettings {
    static let dataFolderName = "AlvidiNote Datos"

    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AlvidiNote", isDirectory: true)
            .appendingPathComponent("ajustes.json")
    }

    private static func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private static func write(_ obj: [String: Any]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: file, options: .atomic)
        }
    }

    static var dataDir: URL? {
        get {
            if let env = ProcessInfo.processInfo.environment["ALVIDINOTE_DATA"], !env.isEmpty { return URL(fileURLWithPath: env) }
            if let p = read()["dataDir"] as? String, FileManager.default.fileExists(atPath: p) {
                return URL(fileURLWithPath: p, isDirectory: true)
            }
            // Sin ajustes (otro Mac, carpeta movida…): si hay datos junto a la app, se usan.
            if Store.isDataFolder(defaultDataDir) { return defaultDataDir }
            return nil
        }
        set {
            var obj = read()
            obj["dataDir"] = newValue?.path
            write(obj)
        }
    }

    /// Si está activo, los agentes (MCP) solo pueden leer: no crean, editan ni archivan nada.
    static var mcpReadOnly: Bool {
        get { read()["mcpReadOnly"] as? Bool ?? false }
        set {
            var obj = read()
            obj["mcpReadOnly"] = newValue
            write(obj)
        }
    }

    /// Carpeta del programa: donde está AlvidiNote.app. Por defecto los datos van ahí, en «data».
    /// Si macOS ejecuta la app desde una ubicación temporal (recién descargada) o desde Aplicaciones, se propone la carpeta de inicio.
    static var defaultDataDir: URL {
        let appFolder = Bundle.main.bundleURL.deletingLastPathComponent()
        let path = appFolder.path
        if Bundle.main.bundleURL.pathExtension != "app" || path.contains("/AppTranslocation/") || path == "/Applications" || path.hasPrefix("/Volumes/") && !FileManager.default.isWritableFile(atPath: path) {
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(dataFolderName, isDirectory: true)
        }
        return appFolder.appendingPathComponent("data", isDirectory: true)
    }

    /// Si la carpeta elegida ya contiene datos de AlvidiNote se usa tal cual; si no, se crea «AlvidiNote Datos» dentro.
    static func dataFolder(for chosen: URL) -> URL {
        Store.isDataFolder(chosen) ? chosen : chosen.appendingPathComponent(dataFolderName, isDirectory: true)
    }
}
