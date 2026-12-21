import Foundation

/// Pruebas de los datos y del conector de los asistentes. Van con `AlvidiNote pruebas`, detrás de las del editor
/// (SelfTest.swift), y las pasan «Probar AlvidiNote.command», «Instalar lo probado.command» (que no instala si fallan) y GitHub.
/// Todo pasa en una carpeta temporal que se borra al acabar: nunca leen ni tocan tus datos ni tus ajustes.
/// Vigilan tres cosas: que leer y guardar no cambie nada que no se haya tocado, que trocear una página en bloques y volver
/// a juntarla no pierda nada, y que el conector cambie solo lo que se le pide (y nada si no debe).
enum DataTests {
    private static var failed = 0
    private static var passed = 0
    private static let fm = FileManager.default
    /// La carpeta temporal de estas pruebas (la pone `isolate`).
    private static var sandbox: URL?

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("✓ \(name)") } else { failed += 1; print("✗ \(name) — \(detail())") }
    }

    private static func shown(_ t: String) -> String { "«" + t.replacingOccurrences(of: "\n", with: "⏎") + "»" }

    /// Lo primero de todo, antes incluso de las pruebas del editor: los datos y los ajustes apuntan a una carpeta temporal.
    /// Así, aunque algo se saliera de lo previsto, no podría llegar a tus datos ni a tus ajustes.
    static func isolate() {
        let box = fm.temporaryDirectory.appendingPathComponent("alvidinote-pruebas-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: box, withIntermediateDirectories: true)
        sandbox = box
        setenv("ALVIDINOTE_DATA", box.appendingPathComponent("datos", isDirectory: true).path, 1)
        setenv("ALVIDINOTE_AJUSTES", box.appendingPathComponent("ajustes.json").path, 1)
    }

    static func run() -> Bool {
        if sandbox == nil { isolate() }
        guard let box = sandbox else { check("Hay carpeta temporal para las pruebas", false); return finish() }
        defer { try? fm.removeItem(at: box) }
        print("")
        let isolated = AppSettings.file.path == box.appendingPathComponent("ajustes.json").path
        check("Las pruebas usan sus propios ajustes, no los tuyos", isolated, AppSettings.file.path)
        guard isolated else { return finish() }
        storage(box)
        oddFiles(box)
        examples(box)
        blocks()
        connector(box)
        server(box)
        favorites(box)
        views(box)
        appUpdate(box)
        return finish()
    }

    private static func finish() -> Bool {
        print(failed == 0 ? "\nTodas las pruebas de datos y del conector pasan (\(passed))."
                          : "\nFallan \(failed) de \(passed + failed) pruebas de datos y del conector.")
        return failed == 0
    }

    // MARK: Ayudas

    /// Cada archivo de una carpeta (y de lo que tiene dentro) con su contenido y su fecha: para ver si algo se ha reescrito.
    private static func picture(_ dir: URL) -> [String: (Data, Date)] {
        var out: [String: (Data, Date)] = [:]
        guard let walker = fm.enumerator(atPath: dir.path) else { return out }
        for case let relative as String in walker {
            let full = dir.appendingPathComponent(relative).path
            guard let attrs = try? fm.attributesOfItem(atPath: full), attrs[.type] as? FileAttributeType == .typeRegular,
                  let data = fm.contents(atPath: full) else { continue }
            out[relative] = (data, attrs[.modificationDate] as? Date ?? .distantPast)
        }
        return out
    }

    /// Los archivos que han cambiado (o aparecido, o desaparecido) entre dos fotos de una carpeta.
    private static func changed(_ a: [String: (Data, Date)], _ b: [String: (Data, Date)]) -> [String] {
        Set(a.keys).union(b.keys).sorted().filter { key in
            guard let x = a[key], let y = b[key] else { return true }
            return x.0 != y.0 || x.1 != y.1
        }
    }

    private static let embedded = try! NSRegularExpression(pattern: #"<!-- (?:base|pagina):([A-Za-z0-9_-]+)"#)

    /// Lo que tiene que sobrevivir de un texto: sus palabras y los ids de lo que lleva insertado (bases y subpáginas).
    private static func pieces(_ md: String) -> Set<String> {
        let ns = md as NSString
        var out = Set(embedded.matches(in: md, range: NSRange(location: 0, length: ns.length)).map { "id:" + ns.substring(with: $0.range(at: 1)) })
        let bare = md.replacingOccurrences(of: #"<!--.*?-->"#, with: " ", options: .regularExpression)
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "|"))
        for word in bare.components(separatedBy: separators) where word.contains(where: { !"-:`".contains($0) }) { out.insert(word) }
        return out
    }

    private static func lost(_ before: String, _ after: String) -> [String] { pieces(before).subtracting(pieces(after)).sorted() }

    /// La carpeta engine/Tests/ejemplo: junto a donde se lanzan las pruebas o subiendo desde la app.
    private static func exampleFolder() -> URL? {
        var places = [URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)]
        var dir = Bundle.main.bundleURL
        for _ in 0..<5 { dir = dir.deletingLastPathComponent(); places.append(dir) }
        return places.map { $0.appendingPathComponent("Tests/ejemplo", isDirectory: true) }
            .first { fm.fileExists(atPath: $0.appendingPathComponent("paginas").path) }
    }

    // MARK: Guardar y leer

    private static func storage(_ box: URL) {
        let root = box.appendingPathComponent("almacen", isDirectory: true)
        guard let store = try? Store(root: root) else { check("Almacén: se abre una carpeta nueva", false); return }
        let ignore = (try? String(contentsOf: root.appendingPathComponent(".gitignore"), encoding: .utf8)) ?? ""
        check("Almacén: la carpeta de datos lleva un .gitignore que impide subirla a GitHub", ignore.components(separatedBy: "\n").contains("*"), shown(ignore))

        let title = "Título \"raro\" con ---\ny salto: {llaves} [corchetes] ñ 🐉"
        let text = """
        # Encabezado con tildes: ñandú, acción y 🐉

        Línea con dos espacios al final\u{20}\u{20}
        \tLínea con tabulador
        ---
        Texto tras una raya, que no es el final de la cabecera.

        ```swift
        let raya = "---"
        ```

        | a \\| b | c |
        | --- | --- |
        | {blue} uno<br>dos | 3 |

        <!-- pagina:abcd1234 -->
        <!-- base:efgh5678 -->
        """
        do {
            let page = try store.create(title: title, content: text)
            let id = page.meta.id
            let file = store.pagesDir.appendingPathComponent(id + ".md")
            let back = try store.get(id)
            check("Guardar y leer: el texto vuelve igual, letra por letra", back.content.trimmingCharacters(in: .newlines) == text, shown(back.content))
            check("Guardar y leer: el título vuelve igual, con comillas, rayas y saltos", back.meta.title == title, shown(back.meta.title))
            check("Guardar y leer: la cabecera se entiende (no sale como estropeada)", back.brokenHeader == nil)
            let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            check("Guardar y leer: el archivo es Markdown que se lee a simple vista", raw.hasPrefix("---\n{") && raw.contains(text))

            // Abrir y guardar sin cambiar nada (o cambiando solo líneas vacías del final) no reescribe nada.
            let before = picture(root)
            Thread.sleep(forTimeInterval: 0.02)
            try store.update(id) { _ in }
            try store.update(id) { page in let same = page.content; page.content = same }
            try store.update(id) { $0.content += "\n\n" }
            try store.update(id) { $0.meta.title = title }
            let touched = changed(before, picture(root))
            check("Guardar sin cambios: el archivo no se reescribe", touched.isEmpty, touched.joined(separator: ", "))
            check("Guardar sin cambios: no se apuntan versiones en el historial", store.history(id).isEmpty, "\(store.history(id).count) versiones")

            // Un cambio de verdad: lo nuevo se guarda y la versión de antes queda en el historial, idéntica.
            let original = try Data(contentsOf: file)
            try store.update(id) { $0.content = text + "\nLínea nueva" }
            let after = try store.get(id).content.trimmingCharacters(in: .newlines)
            check("Guardar un cambio: lo nuevo se guarda y lo demás sigue igual", after == text + "\nLínea nueva", shown(after))
            let versions = store.history(id)
            let saved = versions.first.flatMap { try? Data(contentsOf: store.historyDir.appendingPathComponent(id).appendingPathComponent($0.id + ".md")) }
            check("Guardar un cambio: la versión de antes queda en el historial, tal cual", versions.count == 1 && saved == original, "\(versions.count) versiones")
            try store.update(id) { $0.content = text + "\nOtra línea" }
            check("Cambios seguidos: no llenan el historial (una copia cada 5 minutos)", store.history(id).count == 1, "\(store.history(id).count) versiones")

            // Un asistente cambia la página mientras el editor la tiene abierta: lo suyo no se pierde sin rastro.
            let known = try store.get(id).meta.updated
            Thread.sleep(forTimeInterval: 0.01)
            try store.update(id) { $0.content = text + "\nLo escribió un asistente" }
            try store.update(id, keepingChangesSince: known) { $0.content = text + "\nLo escribió el editor" }
            let kept = store.history(id).contains { ((try? store.version(id, $0.id).content) ?? "").contains("Lo escribió un asistente") }
            check("Cambio desde fuera mientras se escribe: lo de fuera queda en el historial", kept)

            // Volver a una versión: vuelve su texto, y lo de justo antes también se guarda.
            if let oldest = store.history(id).last {
                let count = store.history(id).count
                Thread.sleep(forTimeInterval: 0.01)
                try store.restore(id, version: oldest.id)
                let restored = try store.get(id).content.trimmingCharacters(in: .newlines)
                check("Restaurar: vuelve el texto de esa versión", restored == text, shown(restored))
                let keptEditor = store.history(id).contains { ((try? store.version(id, $0.id).content) ?? "").contains("Lo escribió el editor") }
                check("Restaurar: lo que había justo antes queda en el historial", store.history(id).count == count + 1 && keptEditor, "\(store.history(id).count) versiones")
            }

            // Archivar solo marca la página: el archivo sigue ahí.
            try store.update(id) { $0.meta.archived = true }
            let archived = try store.get(id).meta.archived
            check("Archivar: el archivo sigue ahí y solo se marca", archived && fm.fileExists(atPath: file.path) && !store.children(of: nil).contains(where: { $0.id == id }))
            try store.update(id) { $0.meta.archived = false }

            // La sangría de la primera línea es parte del texto (un bloque de código sangrado, una lista que empieza más adentro).
            let indented = try store.create(title: "Sangría", content: "    código sangrado al principio\nsigue")
            let indentedBack = try store.get(indented.meta.id).content
            check("Guardar: no se come la sangría de la primera línea", indentedBack.hasPrefix("    código sangrado al principio\nsigue"), shown(indentedBack))

            // Ids con ../ o / no salen de la carpeta de páginas.
            let odd = ["../../fuera", "../historial/x", "a/b", ""]
            let refused = odd.allSatisfy { (try? store.get($0)) == nil && !store.exists($0) } && (try? store.update("../fuera") { $0.content = "x" }) == nil
            check("Ids con ../ o /: no se lee ni se escribe fuera de la carpeta", refused && !fm.fileExists(atPath: root.appendingPathComponent("fuera.md").path))

            // Meter una página dentro de su propia hija no se deja, y no cambia nada.
            let mother = try store.create(title: "Madre")
            let daughter = try store.create(title: "Hija", parent: mother.meta.id)
            let beforeMove = picture(root)
            let moved = (try? store.update(mother.meta.id) { $0.meta.parent = daughter.meta.id }) != nil
            check("Mover una página dentro de su hija: no se deja y no cambia nada", !moved && changed(beforeMove, picture(root)).isEmpty)
        } catch {
            check("Almacén: sin errores inesperados", false, error.localizedDescription)
        }
    }

    /// Archivos tocados a mano o venidos de fuera: se leen sin perder nada y, si no se cambian, no se reescriben.
    private static func oddFiles(_ box: URL) {
        let root = box.appendingPathComponent("archivos-raros", isDirectory: true)
        guard let store = try? Store(root: root) else { check("Archivos raros: se abre una carpeta nueva", false); return }
        func put(_ id: String, _ raw: String) { try? raw.write(to: store.pagesDir.appendingPathComponent(id + ".md"), atomically: true, encoding: .utf8) }
        func raw(_ id: String) -> String { (try? String(contentsOf: store.pagesDir.appendingPathComponent(id + ".md"), encoding: .utf8)) ?? "" }
        let brokenHead = "{ \"title\": \"Rota\", esto no es JSON"
        put("rota000001", "---\n\(brokenHead)\n---\n\nTexto que hay que conservar.\n")
        put("sinfecha01", "---\n{\"title\": \"Sin fechas\"}\n---\n\nTexto de una página tocada a mano.\n")
        put("sincabeza1", "Una nota escrita a mano, sin cabecera.\n\n- con una lista\n")
        put("windows001", "---\r\n{\"title\": \"De Windows\", \"created\": \"2026-12-01T10:00:00Z\", \"updated\": \"2026-12-01T10:00:00Z\"}\r\n---\r\n\r\nLínea uno\r\nLínea dos\r\n")
        store.forgetRecent()
        do {
            let broken = try store.get("rota000001")
            check("Cabecera estropeada: se avisa y el texto se lee", broken.brokenHeader != nil && broken.content.contains("Texto que hay que conservar."), shown(broken.meta.title))
            let gaps = try store.get("sinfecha01")
            check("Cabecera a la que le faltan datos: se completa sin tocar el texto",
                  gaps.brokenHeader == nil && gaps.meta.title == "Sin fechas" && gaps.content.contains("Texto de una página tocada a mano."), shown(gaps.meta.title))
            let loose = try store.get("sincabeza1")
            check("Archivo sin cabecera: se lee entero como texto", loose.content.contains("Una nota escrita a mano, sin cabecera.\n\n- con una lista"), shown(loose.content))
            let windows = try store.get("windows001")
            check("Archivo con saltos de línea de Windows: se lee igual",
                  windows.meta.title == "De Windows" && windows.content.trimmingCharacters(in: .newlines) == "Línea uno\nLínea dos", shown(windows.content))

            let before = picture(store.pagesDir)
            Thread.sleep(forTimeInterval: 0.02)
            for id in ["rota000001", "sinfecha01", "sincabeza1", "windows001"] { try store.update(id) { _ in } }
            let touched = changed(before, picture(store.pagesDir))
            check("Archivos raros: abrirlos y guardarlos sin cambios no los reescribe", touched.isEmpty, touched.joined(separator: ", "))

            try store.update("rota000001") { $0.content = "Texto cambiado." }
            check("Cabecera estropeada: al guardar un cambio se conserva letra por letra",
                  raw("rota000001").hasPrefix("---\n\(brokenHead)\n---\n") && raw("rota000001").contains("Texto cambiado."), shown(raw("rota000001")))
            try store.update("sincabeza1") { $0.content += "Añadido" }
            let added = raw("sincabeza1")
            check("Archivo sin cabecera: al guardar un cambio gana cabecera y conserva su texto",
                  added.hasPrefix("---\n{") && added.contains("Una nota escrita a mano, sin cabecera.\n\n- con una lista\nAñadido"), shown(added))
        } catch {
            check("Archivos raros: sin errores inesperados", false, error.localizedDescription)
        }
    }

    /// Las páginas de ejemplo (engine/Tests/ejemplo), copiadas aparte: abrirlas no cambia nada y en bloques no pierden nada.
    private static func examples(_ box: URL) {
        guard let source = exampleFolder() else { print("(no están a mano las páginas de ejemplo: se saltan sus pruebas)"); return }
        let root = box.appendingPathComponent("ejemplo", isDirectory: true)
        do { try fm.copyItem(at: source, to: root) } catch { check("Ejemplo: se copia aparte", false, error.localizedDescription); return }
        guard let store = try? Store(root: root) else { check("Ejemplo: se abre", false); return }
        let pages = store.list()
        let files = ((try? fm.contentsOfDirectory(atPath: store.pagesDir.path)) ?? []).filter { $0.hasSuffix(".md") }
        check("Ejemplo: se leen todas sus páginas (\(files.count))", !files.isEmpty && pages.count == files.count, "\(pages.count) de \(files.count)")
        check("Ejemplo: ninguna sale como estropeada", pages.allSatisfy { !$0.title.hasPrefix("⚠️") }, pages.filter { $0.title.hasPrefix("⚠️") }.map(\.id).joined(separator: ", "))

        let before = picture(root)
        Thread.sleep(forTimeInterval: 0.02)
        for page in pages { _ = try? store.update(page.id) { _ in } }
        let saved = changed(before, picture(root))
        check("Ejemplo: guardar sin cambios no reescribe ninguna página", saved.isEmpty, saved.joined(separator: ", "))
        MainActor.assumeIsolated {
            for page in pages {
                let doc = PageDoc()
                doc.load(store, page.id)
                doc.flush()
            }
        }
        let opened = changed(before, picture(root))
        check("Ejemplo: abrir cada página en el editor y salir no cambia nada", opened.isEmpty, opened.joined(separator: ", "))

        // Lo que hace el editor al escribir en una página: trocearla en bloques y volver a juntarla.
        var lostIn: [String] = [], unstable: [String] = []
        for page in pages where !page.isWhiteboard {
            let content = (try? store.get(page.id).content) ?? ""
            let once = Segments.serialize(Segments.parse(content))
            let gone = lost(content, once)
            if !gone.isEmpty { lostIn.append("\(page.displayTitle): \(gone.joined(separator: " "))") }
            if Segments.serialize(Segments.parse(once)) != once { unstable.append(page.displayTitle) }
        }
        check("Ejemplo: al pasar por bloques no se pierde nada de ninguna página", lostIn.isEmpty, lostIn.joined(separator: "; "))
        check("Ejemplo: pasar por bloques dos veces deja lo mismo que una", unstable.isEmpty, unstable.joined(separator: ", "))
    }

    // MARK: Bloques (Segments)

    private static func blocks() {
        // Una página con un bloque de cada clase, escrita como la escribe la app: trocearla y juntarla la deja igual.
        let page = """
        Primer párrafo con **negrita** y [enlace](https://example.com).

        | {blue} Rol | Nota |
        | --- | --- |
        | a \\| b | uno<br>dos |

        ```swift
        let raya = "---"
        | no es tabla |
        <!-- base:noesbase -->
        ```

        <!-- base:base000001 -->

        <!-- pagina:pagina0001 -->
        <!-- pagina:pagina0002 blue -->

        <!-- enlace: Web | https://example.com -->
        <!-- enlace: GitHub | https://github.com -->

        <!-- widget:recientes -->

        <!-- fila -->

        <!-- pagina:pagina0003 -->

        <!-- base:base000002 -->

        <!-- /fila -->

        <!-- cubo: Enlaces web -->

        <!-- enlace: Web | https://example.com -->

        <!-- /cubo -->

        <!-- desplegable abierto: Título del desplegable -->
        Texto dentro
        - con lista
        <!-- /desplegable -->

        <!-- destacado: 💡 | blue -->
        Un aviso
        <!-- /destacado -->

        <!-- base:huecoaaaa -->



        <!-- base:huecobbbb -->

        Último párrafo.
        """
        let segs = Segments.parse(page)
        let again = Segments.serialize(segs)
        check("Bloques: una página con todos los tipos de bloque vuelve igual, letra por letra", again == page, shown(again))
        let kinds = segs.map { seg -> String in
            switch seg {
            case .text: return "texto"
            case .table: return "tabla"
            case .code: return "código"
            case .database: return "base"
            case .pageLink: return "subpágina"
            case .link: return "enlace"
            case .widget: return "widget"
            case .row: return "fila"
            case .box: return "cubo"
            case .note: return "nota"
            }
        }
        check("Bloques: cada bloque se reconoce como lo que es",
              kinds == ["texto", "tabla", "código", "base", "subpágina", "subpágina", "enlace", "enlace", "widget", "fila", "cubo", "nota", "nota", "base", "texto", "base", "texto"],
              kinds.joined(separator: ", "))

        // Escribir en un párrafo no cambia nada de lo demás.
        var edited = segs
        if case .text(let id, _) = edited[0] { edited[0] = .text(id: id, "Primer párrafo cambiado.") }
        let expected = page.replacingOccurrences(of: "Primer párrafo con **negrita** y [enlace](https://example.com).", with: "Primer párrafo cambiado.")
        check("Bloques: escribir en un párrafo no toca el resto de la página", Segments.serialize(edited) == expected, shown(Segments.serialize(edited)))

        // Lo escrito a mano, a medias o en sitios raros: no se pierde nada, y a la segunda vuelta ya no cambia.
        let messy = [
            "Texto suelto\n<!-- fila -->\nTexto metido en una fila\n<!-- pagina:pagina0001 -->\n<!-- /fila -->\nFin",
            "<!-- cubo: Caja -->\nTexto metido en un cubo\n<!-- base:base000001 -->\n<!-- /cubo -->",
            "<!-- fila -->\n<!-- pagina:pagina0001 -->\nuna fila sin cerrar",
            "<!-- desplegable: Sin cerrar -->\nTexto de un desplegable sin cerrar",
            "```\ncódigo sin cerrar\n| a | b |",
            "| a | b |\n|:---|---:|\n| 1 | 2 | 3 |\n| 4 |",
            "Antes\n\n\n\n\n<!-- base:base000001 -->\n\n\n\n\nDespués",
            "- [ ] tarea\n- [x] hecha\n> cita\n1. uno\n\t- sangrado\n![imagen](../adjuntos/x.png)",
        ]
        var lostIn: [String] = [], unstable: [String] = []
        for md in messy {
            let once = Segments.serialize(Segments.parse(md))
            let gone = lost(md, once)
            if !gone.isEmpty { lostIn.append("\(shown(md)): \(gone.joined(separator: " "))") }
            if Segments.serialize(Segments.parse(once)) != once { unstable.append(shown(md)) }
        }
        check("Bloques: con lo escrito a mano o a medias no se pierde nada", lostIn.isEmpty, lostIn.joined(separator: "; "))
        check("Bloques: con lo escrito a mano o a medias, a la segunda vuelta ya no cambia", unstable.isEmpty, unstable.joined(separator: "; "))

        let single = "| una línea suelta con barras |\nY texto debajo"
        check("Bloques: una línea suelta con barras sigue siendo texto", Segments.serialize(Segments.parse(single)) == single)
        let code = "```\n  sangría\n| no es tabla |\n<!-- pagina:noespagina -->\n```"
        let codeSegs = Segments.parse(code)
        check("Bloques: dentro de un bloque de código no se reconoce nada y no cambia nada",
              Segments.serialize(codeSegs) == code && codeSegs.filter { !$0.isText }.count == 1, shown(Segments.serialize(codeSegs)))
    }

    // MARK: Aviso de versión nueva

    /// La franja amarilla de «hay versión nueva» sale cuando el programa del disco cambia y ya está entero, y no antes.
    /// Se prueba con un archivo de mentira en la carpeta temporal haciendo de programa.
    private static func appUpdate(_ box: URL) {
        let exe = box.appendingPathComponent("programa-de-mentira")
        let next = box.appendingPathComponent("programa-nuevo")
        try? Data("versión de antes".utf8).write(to: exe)
        MainActor.assumeIsolated {
            let update = AppUpdate(executable: exe.path)
            update.check(); update.check()
            check("Versión nueva: sin instalar nada no sale el aviso", !update.ready)
            // Como hace «Instalar lo probado»: se quita el programa y se pone el nuevo (otro archivo, otra fecha).
            try? fm.removeItem(at: exe)
            update.check()
            check("Versión nueva: con el programa a medio cambiar (no está) no sale el aviso", !update.ready)
            try? Data("versión nueva, que ocupa algo más".utf8).write(to: next)
            try? fm.moveItem(at: next, to: exe)
            update.check()
            check("Versión nueva: recién puesta, aún no avisa (puede estar a medias)", !update.ready)
            update.check()
            check("Versión nueva: puesta y entera, sale el aviso para reiniciar", update.ready)
            // Ya reiniciada, con la nueva: no vuelve a avisar. Otra compilación del mismo tamaño sí (cambia la fecha).
            let after = AppUpdate(executable: exe.path)
            after.check(); after.check()
            check("Versión nueva: después de reiniciar ya no avisa", !after.ready)
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: exe.path)
            after.check(); after.check()
            check("Versión nueva: avisa también si la nueva ocupa lo mismo que la de antes", after.ready)
            let missing = AppUpdate(executable: box.appendingPathComponent("no-existe").path)
            missing.check(); missing.check()
            check("Versión nueva: si no se sabe dónde está el programa, nunca avisa", !missing.ready)
        }
    }

    // MARK: Favoritos de la barra lateral

    /// Las cuentas de los favoritos (añadir, quitar, cambiar de sitio, cuáles se ven) y lo que el conector cuenta de
    /// ellos. No pasan por las preferencias de la app: escriben su propio organizacion.json en la carpeta temporal.
    private static func favorites(_ box: URL) {
        var list: [String] = []
        for id in ["a", "b", "c"] { list = FavoriteList.toggled(list, id) }
        check("Favoritos: se añaden al final, en el orden en que se marcan", list == ["a", "b", "c"], "\(list)")
        check("Favoritos: marcar otra vez la quita y deja las demás en su sitio", FavoriteList.toggled(list, "b") == ["a", "c"])
        let moves: [(String, Int, [String])] = [("a", 3, ["b", "c", "a"]), ("c", 0, ["c", "a", "b"]), ("a", 2, ["b", "a", "c"]),
                                                ("c", 1, ["a", "c", "b"]), ("b", 1, list), ("b", 2, list), ("z", 0, list)]
        let wrong = moves.filter { FavoriteList.moved(list, $0.0, toGap: $0.1) != $0.2 }.map { "\($0.0)→\($0.1)" }
        check("Favoritos: arrastrar lleva cada una al hueco donde se suelta (y junto a sí misma no cambia nada)", wrong.isEmpty, wrong.joined(separator: ", "))
        check("Favoritos: viajan con los datos en organizacion.json", PrefsMirror.keys.contains(FavoriteList.key))

        let root = box.appendingPathComponent("favoritos", isDirectory: true)
        guard let store = try? Store(root: root) else { check("Favoritos: se abre una carpeta nueva", false); return }
        let tools = Tools(store: store)
        func outline() -> String { (try? tools.call("outline", [:])) ?? "" }
        do {
            let a = try store.create(title: "Proyecto A").meta.id
            let b = try store.create(title: "Proyecto B").meta.id
            let inside = try store.create(title: "Dentro de B", parent: b).meta.id
            let c = try store.create(title: "Proyecto C").meta.id
            let plain = outline()
            check("Favoritos: sin favoritos, el índice del conector es el de siempre", !plain.contains("Favoritos") && plain.contains("Proyecto A"), shown(plain))

            let before = picture(store.pagesDir)
            let saved: [String: Any] = [FavoriteList.key: [c, "noexiste01", inside, a, c], "expanded": [b]]
            try JSONSerialization.data(withJSONObject: saved, options: [.prettyPrinted, .sortedKeys])
                .write(to: root.appendingPathComponent("organizacion.json"))
            check("Favoritos: se leen de organizacion.json tal cual, en su orden", FavoriteList.read(dataDir: root) == [c, "noexiste01", inside, a, c])
            let shownIds = FavoriteList.visible(FavoriteList.read(dataDir: root), in: store.list()).map(\.id)
            check("Favoritos: se ven en su orden, sin las que no existen y sin repetir", shownIds == [c, inside, a], "\(shownIds)")

            let text = outline()
            let head = text.components(separatedBy: "Todas las páginas:").first ?? ""
            let order = ["Proyecto C", "Dentro de B", "Proyecto A"].compactMap { head.range(of: $0)?.lowerBound }
            check("Favoritos: el conector los da arriba del índice, en su orden y con sus ids",
                  text.hasPrefix("Favoritos del usuario") && order.count == 3 && order == order.sorted() && head.contains("[\(c)]")
                    && !head.contains("Proyecto B") && text.contains("Todas las páginas:"), shown(text))
            check("Favoritos: el índice desde una página no los repite", !((try? tools.call("outline", ["from": b])) ?? "").contains("Favoritos"))

            try store.update(b) { $0.meta.archived = true }
            store.forgetRecent()
            let afterArchive = FavoriteList.visible(FavoriteList.read(dataDir: root), in: store.list()).map(\.id)
            check("Favoritos: los de dentro de algo archivado no se ven", afterArchive == [c, a], "\(afterArchive)")
            try store.update(b) { $0.meta.archived = false }
            store.forgetRecent()
            let back = FavoriteList.visible(FavoriteList.read(dataDir: root), in: store.list()).map(\.id)
            check("Favoritos: al sacarlo del Archivo vuelven a su sitio", back == [c, inside, a], "\(back)")

            try "{ esto no es JSON".write(to: root.appendingPathComponent("organizacion.json"), atomically: true, encoding: .utf8)
            check("Favoritos: con organizacion.json estropeado no hay ninguno (y el índice sale igual)",
                  FavoriteList.read(dataDir: root).isEmpty && !outline().contains("Favoritos"))
            // Archivar y desarchivar B sí cambia su archivo; lo que no puede es cambiar ninguna otra página.
            let touched = changed(before, picture(store.pagesDir)).filter { $0 != b + ".md" }
            check("Favoritos: leerlos y dar el índice no tocan ninguna página", touched.isEmpty, touched.joined(separator: ", "))
        } catch {
            check("Favoritos: sin errores inesperados", false, error.localizedDescription)
        }
    }

    // MARK: Orden y filtros guardados de las bases de datos

    /// El orden y los filtros se guardan en la cabecera de la base, en JSON que se lee a simple vista, y vuelven igual.
    /// Cada forma de filtrar quita solo lo que debe, las filas sin valor van al final al ordenar y lo guardado por
    /// versiones anteriores ("filters") se sigue entendiendo.
    private static func views(_ box: URL) {
        let root = box.appendingPathComponent("vistas", isDirectory: true)
        guard let store = try? Store(root: root) else { check("Orden y filtros: se abre una carpeta nueva", false); return }
        let schema = [PropDef(id: "nombre", name: "Nombre", type: .title),
                      PropDef(id: "precio", name: "Precio", type: .number),
                      PropDef(id: "estado", name: "Estado", type: .select, options: [SelectOption(name: "Pendiente", color: "gray"),
                                                                                     SelectOption(name: "En curso", color: "blue"),
                                                                                     SelectOption(name: "Hecho", color: "green")]),
                      PropDef(id: "etiquetas", name: "Etiquetas", type: .multiSelect, options: [SelectOption(name: "casa", color: "red"),
                                                                                              SelectOption(name: "trabajo", color: "blue")]),
                      PropDef(id: "fecha", name: "Fecha", type: .date),
                      PropDef(id: "hecho", name: "Hecho", type: .checkbox),
                      PropDef(id: "nota", name: "Nota", type: .text)]
        do {
            let db = try store.create(title: "Base con vista", database: true, schema: schema)
            let dbId = db.meta.id
            let lines: [(String, [String: PropValue])] = [
                ("Fila 10", ["precio": .number(30), "estado": .text("Hecho"), "etiquetas": .list(["casa"]), "fecha": .text("2026-12-14"),
                             "hecho": .bool(true), "nota": .text("Llamar a María")]),
                ("Fila 2", ["precio": .number(5), "estado": .text("Pendiente"), "etiquetas": .list(["trabajo"]), "fecha": .text("2026-12-20"),
                            "hecho": .bool(false)]),
                ("Fila 1", ["estado": .text("En curso"), "etiquetas": .list(["casa", "trabajo"]), "fecha": .text("2026-11-30"), "nota": .text("árbol")]),
                ("Ácaro", ["precio": .number(12.5), "hecho": .bool(true), "nota": .text("")]),
                ("", ["precio": .number(12.5), "estado": .text("Hecho")]),
            ]
            for (title, props) in lines { _ = try store.create(title: title, parent: dbId, props: props) }
            let rows = store.children(of: dbId)
            // Miércoles 16 de diciembre de 2026: su semana va del lunes 14 al domingo 20.
            let today = DbRules.date("2026-12-16") ?? Date()
            func visible(_ filters: [DbFilter], sort: DbSort? = nil, legacy: [String: String]? = nil) -> [String] {
                var v = DbView(kind: "table")
                v.filter = filters.isEmpty ? nil : filters
                v.filters = legacy
                v.sort = sort
                return DbRules.apply(rows, view: v, schema: schema, today: today).map { $0.title.isEmpty ? "(sin título)" : $0.title }
            }
            func rule(_ prop: String, _ op: FilterOp, _ value: String? = nil, _ values: [String]? = nil) -> DbFilter {
                DbFilter(prop: prop, op: op.rawValue, value: value, values: values)
            }
            func same(_ got: [String], _ want: [String]) -> Bool { Set(got) == Set(want) && got.count == want.count }

            var got = visible([rule("nota", .contains, "maria")])
            check("Filtrar texto: «contiene» no distingue mayúsculas ni tildes", got == ["Fila 10"], "\(got)")
            got = visible([rule("nota", .notContains, "maria")])
            check("Filtrar texto: «no contiene» deja también las vacías", got.count == 4 && !got.contains("Fila 10"), "\(got)")
            got = visible([rule("precio", .greater, "10")])
            check("Filtrar números: mayor que", same(got, ["Fila 10", "Ácaro", "(sin título)"]), "\(got)")
            got = visible([rule("precio", .equal, "12,5")])
            check("Filtrar números: igual a, con coma", same(got, ["Ácaro", "(sin título)"]), "\(got)")
            got = visible([rule("precio", .notEqual, "5")])
            check("Filtrar números: distinto de (las vacías también lo son)", same(got, ["Fila 10", "Fila 1", "Ácaro", "(sin título)"]), "\(got)")
            got = visible([rule("estado", .is, nil, ["Hecho", "En curso"])])
            check("Filtrar selección: es cualquiera de las marcadas", same(got, ["Fila 10", "Fila 1", "(sin título)"]), "\(got)")
            got = visible([rule("estado", .isNot, nil, ["Hecho"])])
            check("Filtrar selección: «no es» deja también las vacías", same(got, ["Fila 2", "Fila 1", "Ácaro"]), "\(got)")
            got = visible([rule("etiquetas", .is, nil, ["casa"])])
            check("Filtrar etiquetas: las que tienen esa", same(got, ["Fila 10", "Fila 1"]), "\(got)")
            got = visible([rule("etiquetas", .empty)])
            check("Filtrar etiquetas: vacías", same(got, ["Ácaro", "(sin título)"]), "\(got)")
            got = visible([rule("fecha", .thisWeek)])
            check("Filtrar fechas: esta semana (de lunes a domingo)", same(got, ["Fila 10", "Fila 2"]), "\(got)")
            got = visible([rule("fecha", .thisMonth)])
            check("Filtrar fechas: este mes", same(got, ["Fila 10", "Fila 2"]), "\(got)")
            got = visible([rule("fecha", .before, "today")])
            check("Filtrar fechas: antes de hoy", same(got, ["Fila 10", "Fila 1"]), "\(got)")
            got = visible([rule("fecha", .onOrAfter, "today")])
            check("Filtrar fechas: desde hoy", got == ["Fila 2"], "\(got)")
            got = visible([rule("fecha", .is, "2026-11-30")])
            check("Filtrar fechas: un día", got == ["Fila 1"], "\(got)")
            got = visible([rule("hecho", .checked)])
            check("Filtrar casillas: marcadas", same(got, ["Fila 10", "Ácaro"]), "\(got)")
            got = visible([rule("estado", .is, nil, ["Hecho"]), rule("precio", .greater, "20")])
            check("Varios filtros: tienen que cumplirse todos", got == ["Fila 10"], "\(got)")
            got = visible([rule("nota", .contains, " "), rule("precio", .greater), rule("borrada", .is, nil, ["x"]), rule("estado", .is)])
            check("Filtros a medias o de columnas que ya no existen: no quitan nada", got.count == 5, "\(got)")
            got = visible([], legacy: ["estado": "Hecho"])
            let empty = visible([], legacy: ["estado": ""])
            check("Filtros guardados por versiones anteriores: se siguen entendiendo", same(got, ["Fila 10", "(sin título)"]) && empty == ["Ácaro"], "\(got) \(empty)")

            got = visible([], sort: DbSort(prop: "precio", descending: true))
            check("Ordenar números de mayor a menor: las vacías al final y los empates como estaban",
                  got == ["Fila 10", "Ácaro", "(sin título)", "Fila 2", "Fila 1"], "\(got)")
            got = visible([], sort: DbSort(prop: "precio", descending: false))
            check("Ordenar números de menor a mayor: las vacías también al final", got == ["Fila 2", "Ácaro", "(sin título)", "Fila 10", "Fila 1"], "\(got)")
            got = visible([], sort: DbSort(prop: "nombre", descending: false))
            check("Ordenar por nombre: Fila 2 antes que Fila 10, y sin tildes que estorben", got == ["Ácaro", "Fila 1", "Fila 2", "Fila 10", "(sin título)"], "\(got)")
            got = visible([], sort: DbSort(prop: "estado", descending: false))
            check("Ordenar una selección: en el orden de sus opciones, no por el abecedario",
                  got == ["Fila 2", "Fila 1", "Fila 10", "(sin título)", "Ácaro"], "\(got)")
            got = visible([rule("hecho", .unchecked)], sort: DbSort(prop: "fecha", descending: true))
            check("Ordenar fechas, con un filtro puesto", got == ["Fila 2", "Fila 1", "(sin título)"], "\(got)")

            // Guardado en la cabecera de la base, legible, y vuelve igual.
            var view = DbView(kind: "table")
            view.sort = DbSort(prop: "precio", descending: true)
            view.filter = [rule("estado", .is, nil, ["Hecho"]), rule("fecha", .onOrAfter, "today")]
            _ = try store.update(dbId) { $0.meta.view = view }
            let back = try store.get(dbId)
            let raw = (try? String(contentsOf: store.pagesDir.appendingPathComponent(dbId + ".md"), encoding: .utf8)) ?? ""
            check("Orden y filtros: se guardan en la base y vuelven igual al leerla", back.meta.view == view && back.brokenHeader == nil)
            check("Orden y filtros: en el archivo se leen a simple vista",
                  raw.contains("\"sort\" : {") && raw.contains("\"dir\" : \"desc\"") && raw.contains("\"op\" : \"is\"") && raw.contains("\"Hecho\""),
                  shown(String(raw.prefix(900))))

            let tools = Tools(store: store)
            let read = (try? tools.call("read_page", ["id": dbId])) ?? ""
            let query = (try? tools.call("query_database", ["id": dbId])) ?? ""
            let line = "Vista guardada en la app: ordenada por Precio, de mayor a menor · filtros: Estado: Hecho; Fecha desde hoy"
            check("Conector: dice a los asistentes cómo está ordenada y filtrada la base", read.contains(line) && query.contains(line),
                  shown(String(read.prefix(500))))
        } catch {
            check("Orden y filtros: sin errores inesperados", false, error.localizedDescription)
        }
    }

    // MARK: Conector de los asistentes (las herramientas, desde dentro)

    private static func connector(_ box: URL) {
        let root = box.appendingPathComponent("conector", isDirectory: true)
        guard let store = try? Store(root: root) else { check("Conector: se abre una carpeta nueva", false); return }
        let tools = Tools(store: store)
        AppSettings.mcpReadOnly = false
        func call(_ name: String, _ args: [String: Any]) -> (ok: Bool, text: String) {
            do { return (true, try tools.call(name, args)) } catch { return (false, error.localizedDescription) }
        }
        func file(_ id: String) -> String { (try? String(contentsOf: store.pagesDir.appendingPathComponent(id + ".md"), encoding: .utf8)) ?? "" }
        func content(_ id: String) -> String { ((try? store.get(id).content) ?? "").trimmingCharacters(in: .newlines) }

        let start = """
        Introducción.

        ## Tareas

        Hacer A

        ## Notas

        Nota uno

        <!-- base:base000001 -->

        <!-- pagina:pagina0001 -->

        | Unidad | Coste |
        | --- | --- |
        | Lancero | 10 |
        | Arquero | 8 |
        """
        let created = call("create_page", ["title": "Proyecto de prueba", "content": start])
        guard created.ok, let id = store.list().first(where: { $0.title == "Proyecto de prueba" })?.id else {
            check("Conector: crea una página", false, created.text)
            return
        }
        check("Conector: crea una página con el texto tal cual", content(id) == start, shown(content(id)))
        let read = call("read_page", ["id": "Proyecto de prueba"])
        check("Conector: lee una página por su título", read.ok && read.text.contains("Hacer A") && read.text.contains("Base de datos insertada: base000001"),
              shown(String(read.text.prefix(300))))

        let replaced = call("update_page", ["id": id, "find": "Hacer A", "replace": "Hacer B"])
        check("Conector: buscar y cambiar cambia solo ese trozo", replaced.ok && content(id) == start.replacingOccurrences(of: "Hacer A", with: "Hacer B"),
              replaced.text + " " + shown(content(id)))
        let copies = store.history(id)
        let copy = copies.last.flatMap { try? store.version(id, $0.id).content.trimmingCharacters(in: .newlines) }
        check("Conector: antes de cambiar el texto deja una copia en el historial", copy == start, "\(copies.count) copias")

        var before = file(id)
        let missing = call("update_page", ["id": id, "find": "Esto no está", "replace": "x"])
        check("Conector: si no encuentra el texto, lo dice y no cambia nada", !missing.ok && file(id) == before, missing.text)
        let twice = call("update_page", ["id": id, "find": "Nota", "replace": "Apunte"])
        check("Conector: si el texto sale varias veces, lo dice y no cambia nada", !twice.ok && file(id) == before, twice.text)

        let section = call("update_page", ["id": id, "section": "Tareas", "content": "Hacer C"])
        check("Conector: cambiar una sección deja igual el resto de la página",
              section.ok && content(id) == start.replacingOccurrences(of: "Hacer A", with: "Hacer C"), section.text + " " + shown(content(id)))
        let appended = call("update_page", ["id": id, "content": "Añadido al final."])
        check("Conector: añadir al final no toca lo que había (bases y subpáginas insertadas incluidas)",
              appended.ok && content(id) == start.replacingOccurrences(of: "Hacer A", with: "Hacer C") + "\n\nAñadido al final.", shown(content(id)))

        let beforeCell = content(id).components(separatedBy: "\n")
        let cell = call("edit_table", ["id": id, "row": "Arquero", "column": "Coste", "value": "9 | 10\nmás"])
        let afterCell = content(id).components(separatedBy: "\n")
        let differing = zip(beforeCell, afterCell).filter { $0.0 != $0.1 }
        check("Conector: cambiar una celda cambia solo esa fila (con su barra y su salto bien guardados)",
              cell.ok && beforeCell.count == afterCell.count && differing.count == 1 && differing.first?.1 == "| Arquero | 9 \\| 10<br>más |",
              cell.text + " " + differing.map { "\($0.0) → \($0.1)" }.joined(separator: "; "))

        _ = try? store.update(id) { $0.meta.locked = true }
        before = file(id)
        let lockedTries = [call("update_page", ["id": id, "content": "no"]),
                           call("edit_table", ["id": id, "row": "Lancero", "column": "Coste", "value": "1"]),
                           call("archive_page", ["id": id])]
        check("Conector: una página bloqueada no se cambia", lockedTries.allSatisfy { !$0.ok && $0.text.contains("bloqueada") } && file(id) == before,
              lockedTries.map { $0.text }.joined(separator: " / "))
        _ = try? store.update(id) { $0.meta.locked = nil }

        let archive = call("archive_page", ["id": id])
        let isArchived = (try? store.get(id).meta.archived) == true
        let outline = call("outline", [:]).text
        check("Conector: archivar solo marca la página (el archivo sigue ahí)",
              archive.ok && isArchived && fm.fileExists(atPath: store.pagesDir.appendingPathComponent(id + ".md").path) && !outline.contains("Proyecto de prueba"), archive.text)
        let unarchive = call("archive_page", ["id": id, "restore": true])
        check("Conector: se puede sacar del archivo", unarchive.ok && (try? store.get(id).meta.archived) == false, unarchive.text)

        if let oldest = store.history(id).last {
            let restored = call("restore_page", ["id": id, "version": oldest.id])
            check("Conector: vuelve a una versión anterior", restored.ok && content(id) == start, restored.text + " " + shown(content(id)))
        } else {
            check("Conector: vuelve a una versión anterior", false, "no hay versiones")
        }

        let outside = call("read_page", ["id": "../../../etc/passwd"])
        check("Conector: un id con ../ no sale de la carpeta de datos", !outside.ok, outside.text)
        _ = call("create_page", ["title": "Repetida"])
        _ = call("create_page", ["title": "Repetida"])
        let twin = call("read_page", ["id": "Repetida"])
        check("Conector: con dos páginas del mismo título pide el id en vez de adivinar", !twin.ok && twin.text.contains("Hay 2 páginas"), twin.text)

        // Bases de datos: cada valor en su tipo, y lo que no encaja no deja filas a medias.
        let properties: [[String: Any]] = [["name": "Nombre", "type": "title"], ["name": "Precio", "type": "number"],
                                           ["name": "Estado", "type": "select", "options": ["Activo"]]]
        let db = call("create_database", ["title": "Gastos de prueba", "properties": properties])
        guard db.ok, let dbId = store.list().first(where: { $0.title == "Gastos de prueba" })?.id else {
            check("Conector: crea una base de datos", false, db.text)
            return
        }
        let good: [String: Any] = ["Nombre": "Luz", "Precio": "12,5", "Estado": "Nuevo"]
        let row = call("upsert_row", ["database": dbId, "values": good])
        let rows = store.children(of: dbId)
        let luz = rows.first
        check("Conector: crea una fila con cada valor en su tipo (12,5 es un número)",
              row.ok && rows.count == 1 && luz?.title == "Luz" && luz?.props?["precio"] == PropValue.number(12.5) && luz?.props?["estado"] == PropValue.text("Nuevo"),
              row.text + " \(luz?.props ?? [:])")
        let schema = try? store.get(dbId).meta.schema
        check("Conector: una etiqueta nueva se añade a la base de datos", schema?.first(where: { $0.id == "estado" })?.options?.contains(where: { $0.name == "Nuevo" }) == true)
        let notNumber: [String: Any] = ["Nombre": "Agua", "Precio": "doce"]
        let unknownProp: [String: Any] = ["Nombre": "Gas", "Color": "rojo"]
        let wrong = call("upsert_row", ["database": dbId, "values": notNumber])
        let unknown = call("upsert_row", ["database": dbId, "values": unknownProp])
        check("Conector: un valor que no encaja o una propiedad que no existe no crea filas a medias",
              !wrong.ok && !unknown.ok && store.children(of: dbId).count == 1, wrong.text + " / " + unknown.text)
        let filter: [String: Any] = ["Estado": "Nuevo"]
        let query = call("query_database", ["id": dbId, "where": filter])
        check("Conector: consulta una base de datos por una propiedad", query.ok && query.text.contains("Luz") && query.text.contains("· 1 filas"), query.text)

        // En solo lectura, nada cambia.
        AppSettings.mcpReadOnly = true
        before = file(id)
        let blocked = call("update_page", ["id": id, "content": "no"])
        let reading = call("read_page", ["id": id])
        check("Conector en solo lectura: no cambia nada, pero deja leer", !blocked.ok && blocked.text.contains("solo lectura") && reading.ok && file(id) == before, blocked.text)
        AppSettings.mcpReadOnly = false
    }

    // MARK: Conector de los asistentes (de verdad, como lo usa un asistente)

    /// «AlvidiNote mcp» en otro proceso, hablando por su entrada y su salida como con un asistente, con una carpeta de
    /// datos y unos ajustes de prueba.
    private static func server(_ box: URL) {
        guard !TestMode.on, let exe = Bundle.main.executableURL else { return }
        signal(SIGPIPE, SIG_IGN)
        let data = box.appendingPathComponent("servidor", isDirectory: true)
        let pagesDir = data.appendingPathComponent("paginas", isDirectory: true)
        func message(_ id: Int?, _ method: String, _ params: [String: Any]? = nil) -> [String: Any] {
            var m: [String: Any] = ["jsonrpc": "2.0", "method": method]
            if let id { m["id"] = id }
            if let params { m["params"] = params }
            return m
        }
        func tool(_ id: Int, _ name: String, _ args: [String: Any]) -> [String: Any] { message(id, "tools/call", ["name": name, "arguments": args]) }
        func talk(_ calls: [[String: Any]], settings: [String: Any]) -> (answers: [Int: [String: Any]], lines: Int) {
            let file = box.appendingPathComponent("ajustes-servidor.json")
            try? JSONSerialization.data(withJSONObject: settings).write(to: file)
            let process = Process()
            process.executableURL = exe
            process.arguments = ["mcp"]
            var env = ProcessInfo.processInfo.environment
            env["ALVIDINOTE_DATA"] = data.path
            env["ALVIDINOTE_AJUSTES"] = file.path
            process.environment = env
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return ([:], 0) }
            // Si en 20 segundos no ha acabado, se corta: una prueba no se puede quedar colgada.
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
            var lines = Data()
            for call in calls {
                if let d = try? JSONSerialization.data(withJSONObject: call) { lines.append(d); lines.append(0x0A) }
            }
            try? input.fileHandleForWriting.write(contentsOf: lines)
            try? input.fileHandleForWriting.close()
            let out = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            watchdog.cancel()
            var answers: [Int: [String: Any]] = [:]
            let replies = String(decoding: out, as: UTF8.self).split(separator: "\n")
            for line in replies {
                if let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let id = obj["id"] as? Int { answers[id] = obj }
            }
            return (answers, replies.count)
        }
        func result(_ a: [String: Any]?) -> [String: Any] { a?["result"] as? [String: Any] ?? [:] }
        func text(_ a: [String: Any]?) -> String { ((result(a)["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
        func isError(_ a: [String: Any]?) -> Bool { result(a)["isError"] as? Bool == true }
        func names(_ a: [String: Any]?) -> [String] { (result(a)["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? [] }
        func pageCount() -> Int { ((try? fm.contentsOfDirectory(atPath: pagesDir.path)) ?? []).filter { $0.hasSuffix(".md") }.count }

        let hello = message(1, "initialize", ["protocolVersion": "2025-06-18"])
        let first = talk([hello,
                          message(nil, "notifications/initialized"),
                          message(2, "tools/list"),
                          tool(3, "create_page", ["title": "Desde el conector", "content": "Hola desde un asistente"]),
                          tool(4, "read_page", ["id": "Desde el conector"]),
                          tool(5, "update_page", ["id": "Esta página no existe", "content": "x"]),
                          message(6, "metodo/raro")], settings: [:])
        let info = result(first.answers[1])["serverInfo"] as? [String: Any]
        check("Conector por su canal: arranca y se presenta", info?["name"] as? String == "alvidinote" && (result(first.answers[1])["instructions"] as? String ?? "").contains("AlvidiNote"),
              "\(first.answers[1] ?? [:])")
        check("Conector por su canal: contesta a cada petición y a los avisos no", first.lines == 6 && first.answers.count == 6, "\(first.lines) respuestas")
        let all = names(first.answers[2])
        check("Conector por su canal: ofrece todas sus herramientas", all.count == Tools.definitions.count && all.contains("update_page"), "\(all.count) de \(Tools.definitions.count)")
        check("Conector por su canal: crea la página en la carpeta de datos que se le da", text(first.answers[3]).hasPrefix("Creada") && pageCount() == 1, text(first.answers[3]))
        check("Conector por su canal: lee lo que ha creado", text(first.answers[4]).contains("Hola desde un asistente"), text(first.answers[4]))
        check("Conector por su canal: un error vuelve como error", isError(first.answers[5]) && text(first.answers[5]).contains("No hay ninguna página"), text(first.answers[5]))
        check("Conector por su canal: rechaza lo que no conoce", (first.answers[6]?["error"] as? [String: Any])?["code"] as? Int == -32601)

        let second = talk([hello, message(2, "tools/list"), tool(3, "create_page", ["title": "No debería existir"])], settings: ["mcpReadOnly": true])
        let readable = names(second.answers[2])
        check("Conector por su canal en solo lectura: solo ofrece las herramientas de leer",
              !readable.isEmpty && Set(readable).isSubset(of: Tools.readOnlyNames), readable.joined(separator: ", "))
        check("Conector por su canal en solo lectura: no crea nada", isError(second.answers[3]) && pageCount() == 1, text(second.answers[3]))
    }
}
