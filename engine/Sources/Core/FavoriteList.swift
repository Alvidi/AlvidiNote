// Las páginas favoritas: las que salen arriba en la barra lateral, en el orden que se les da (como en Notion).
// Se guardan como una lista de ids con la clave «favoritos», que viaja con los datos en organizacion.json
// (ver PrefsMirror), así que se leen a simple vista. Marcar una página como favorita no toca su archivo:
// es cómo tienes colocada la app, no un cambio de la página (no cambia su fecha ni deja copia en el historial).
import Foundation

enum FavoriteList {
    /// La clave en las preferencias y en organizacion.json.
    static let key = "favoritos"

    /// Con la página añadida al final, o quitada si ya estaba.
    static func toggled(_ list: [String], _ id: String) -> [String] {
        guard !id.isEmpty else { return list }
        return list.contains(id) ? list.filter { $0 != id } : list + [id]
    }

    /// Con la página llevada al hueco `gap`: 0 es arriba del todo y `list.count`, abajo del todo, contando los huecos
    /// con la página todavía en su sitio (así es como se ve mientras se arrastra).
    static func moved(_ list: [String], _ id: String, toGap gap: Int) -> [String] {
        guard let from = list.firstIndex(of: id) else { return list }
        var out = list
        out.remove(at: from)
        out.insert(id, at: max(0, min(out.count, gap > from ? gap - 1 : gap)))
        return out
    }

    /// Las que hay que enseñar, en su orden: sin las que ya no existen, sin las archivadas (o dentro de algo
    /// archivado) y sin repetir. Si se sacan del Archivo, vuelven a salir donde estaban.
    static func visible(_ list: [String], pages: [String: PageMeta], hidden: (String) -> Bool) -> [PageMeta] {
        var seen = Set<String>()
        return list.compactMap { id in
            guard seen.insert(id).inserted, let page = pages[id], !page.archived, !hidden(id) else { return nil }
            return page
        }
    }

    /// Los favoritos guardados en una carpeta de datos (su organizacion.json), para quien no tiene la app abierta:
    /// el conector de los asistentes. Sin archivo, o si no se entiende, no hay ninguno.
    static func read(dataDir: URL) -> [String] {
        guard let data = try? Data(contentsOf: dataDir.appendingPathComponent("organizacion.json")),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        return (saved[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    /// `visible` a partir de la lista completa de páginas de un almacén (archivadas incluidas).
    static func visible(_ list: [String], in all: [PageMeta]) -> [PageMeta] {
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func hidden(_ id: String) -> Bool {
            var cur = byId[id]?.parent
            var seen = Set<String>()
            while let c = cur, seen.insert(c).inserted, let p = byId[c] {
                if p.archived { return true }
                cur = p.parent
            }
            return false
        }
        return visible(list, pages: byId, hidden: hidden)
    }
}
