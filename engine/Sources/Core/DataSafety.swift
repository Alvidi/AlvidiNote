import Foundation

/// Un archivo de datos que existe pero no se ha podido leer (estropeado, o escrito por otra versión de la app).
/// Nunca se pisa a ciegas: antes de seguir se guarda una copia tal cual, con otro nombre, y se avisa.
enum Unreadable {
    /// El aviso para enseñarlo en pantalla (lo recoge la ventana).
    static let notice = Notification.Name("AlvidiNoteArchivoIlegible")

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    /// Lee y descifra un archivo de datos. Si no existe, nil sin más (es la primera vez). Si existe y no se entiende,
    /// se aparta una copia exacta antes de devolver nil, para que lo que se guarde después no se lleve lo que había.
    static func load<T: Decodable>(_ type: T.Type, from file: URL, what: String) -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        setAside(file, what: what)
        return nil
    }

    static func setAside(_ file: URL, what: String) {
        let fm = FileManager.default
        let name = "\(file.deletingPathExtension().lastPathComponent) (no se pudo leer \(stamp.string(from: Date()))).\(file.pathExtension)"
        let copy = file.deletingLastPathComponent().appendingPathComponent(name)
        let text: String
        do {
            try fm.copyItem(at: file, to: copy)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            text = "No se ha podido leer \(what) («\(file.lastPathComponent)»). Para no perder nada, lo que había se ha guardado tal cual en tu carpeta de datos como «\(name)»."
        } catch {
            text = "No se ha podido leer \(what) («\(file.lastPathComponent)») ni guardar una copia aparte: \(error.localizedDescription). Cierra AlvidiNote y copia ese archivo a mano antes de seguir."
        }
        Journal.log("ERROR: " + text)
        DispatchQueue.main.async { NotificationCenter.default.post(name: notice, object: text) }
    }
}
