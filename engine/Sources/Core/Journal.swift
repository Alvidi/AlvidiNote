import Foundation

/// El diario de la app: una línea por cosa que se hace (abrir, crear, mover, arrastrar y soltar, lo que piden los
/// agentes) y por cada error. Sirve para entender qué se estaba intentando cuando algo no sale.
///
/// No apunta lo que se escribe: solo acciones, con el título de la página a la que afectan. Vive con los datos,
/// en `.diario/actividad.log`, y se recorta solo (como mucho, alrededor de 1 MB).
enum Journal {
    private static let queue = DispatchQueue(label: "alvidinote.diario")
    private static var folder: URL?
    private static let limit = 600_000

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func attach(_ root: URL?) {
        queue.async { folder = root?.appendingPathComponent(".diario", isDirectory: true) }
    }

    /// Apunta una línea. `who` dice quién lo hace: la app (el usuario) o un agente.
    static func log(_ what: String, who: String = "app") {
        let now = Date()
        queue.async {
            guard let folder else { return }
            let fm = FileManager.default
            let file = folder.appendingPathComponent("actividad.log")
            if !fm.fileExists(atPath: folder.path) { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            let clean = what.replacingOccurrences(of: "\n", with: " ⏎ ")
            let line = "\(stamp.string(from: now)) [\(who)] \(clean.count > 400 ? String(clean.prefix(400)) + "…" : clean)\n"
            // Al llegar al tope, lo que hay pasa a «anterior» (que sustituye al anterior de antes) y se empieza de cero.
            if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > limit {
                let old = folder.appendingPathComponent("actividad-anterior.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: file, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: file)
            }
        }
    }

    /// Los parámetros de una petición, resumidos: nombres y valores cortos, nunca textos largos.
    static func brief(_ args: [String: Any]) -> String {
        args.keys.sorted().map { key in
            let value = args[key]
            if let s = value as? String { return "\(key)=" + (s.count > 60 ? "«\(s.prefix(60))…» (\(s.count) letras)" : "«\(s)»") }
            if let n = value as? NSNumber { return "\(key)=\(n)" }
            return "\(key)=…"
        }.joined(separator: " ")
    }
}
