// Cómo tienes organizada la app (el orden de Inicio, qué bloques están encogidos o quitados, los filtros de
// Prensa, qué calendarios ocultas, qué páginas están desplegadas, tus favoritos…) se guarda también dentro de la carpeta de
// datos, en organizacion.json. Así, al llevarte la carpeta a otro Mac, todo aparece colocado como lo tenías.
import Foundation

enum PrefsMirror {
    /// Las preferencias que viajan con los datos.
    static let keys = ["inicioOrden", "inicioEncogidos", "inicioQuitados", "prensaFiltro", "prensaVistas",
                       "calendarioVista", "calendariosOcultos", "expanded", "emojisRecientes", "proyectoEncogidos",
                       FavoriteList.key]
    private static var folder: URL?
    private static var observer: NSObjectProtocol?
    private static var pending: DispatchWorkItem?
    private static var lastWritten: Data?

    private static func file(_ dir: URL) -> URL { dir.appendingPathComponent("organizacion.json") }

    private static func snapshot() -> [String: Any] {
        var out: [String: Any] = [:]
        for key in keys {
            if let value = UserDefaults.standard.object(forKey: key), JSONSerialization.isValidJSONObject([value]) { out[key] = value }
        }
        return out
    }

    /// Se llama al abrir una carpeta de datos. Si trae su organización, se aplica; si no, se guarda la de ahora.
    static func attach(_ dir: URL) {
        if folder?.standardizedFileURL != dir.standardizedFileURL {
            folder = dir
            lastWritten = nil
            if let data = try? Data(contentsOf: file(dir)), let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in keys {
                    if let value = saved[key] { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
                }
                lastWritten = data
            } else {
                save()
            }
        }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                // Varios cambios seguidos (arrastrar un bloque) se guardan de una vez.
                pending?.cancel()
                let work = DispatchWorkItem { save() }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
            }
        }
    }

    /// Al cerrar la app: si quedaba un cambio por guardar, se guarda ya.
    static func flushPending() {
        guard let work = pending, !work.isCancelled else { return }
        work.cancel()
        pending = nil
        save()
    }

    private static func save() {
        guard let folder, FileManager.default.fileExists(atPath: folder.path),
              let data = try? JSONSerialization.data(withJSONObject: snapshot(), options: [.prettyPrinted, .sortedKeys]),
              data != lastWritten else { return }
        lastWritten = data
        try? data.write(to: file(folder), options: .atomic)
    }
}
