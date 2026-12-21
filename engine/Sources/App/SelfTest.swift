import AppKit

/// Pruebas del editor de texto que se pasan solas (`AlvidiNote pruebas`): escriben, borran y mueven el cursor sobre
/// textos de ejemplo y comprueban el resultado. Las pasa GitHub en cada subida y «Probar AlvidiNote.command» en el Mac.
/// Cada una nace de un fallo que ya ocurrió: si vuelve, se ve aquí antes de llegar a la app.
enum SelfTest {
    private static var failed = 0
    private static var passed = 0

    private final class Probe: NSObject, NSTextViewDelegate {
        func textDidChange(_ notification: Notification) { (notification.object as? MarkdownTextView)?.restyle() }
    }
    private static let probe = Probe()
    private static var picture: URL?

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("✓ \(name)") } else { failed += 1; print("✗ \(name) — \(detail())") }
    }

    /// Un editor sin ventana con ese texto, ya con sus estilos y colocado.
    private static func editor(_ text: String) -> MarkdownTextView {
        let tv = MarkdownTextView.make()
        tv.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        tv.delegate = probe
        tv.resolveImage = { _ in picture }
        tv.setMarkdown(text)
        settle(tv)
        return tv
    }

    private static func settle(_ tv: MarkdownTextView) {
        if let container = tv.textContainer { tv.layoutManager?.ensureLayout(for: container) }
    }

    private static func attr(_ tv: MarkdownTextView, _ key: NSAttributedString.Key, _ index: Int) -> Any? {
        guard let storage = tv.textStorage, index < storage.length else { return nil }
        return storage.attribute(key, at: index, effectiveRange: nil)
    }

    /// La altura a la que queda el renglón donde está la letra `index`.
    private static func lineTop(_ tv: MarkdownTextView, _ index: Int) -> CGFloat {
        guard let lm = tv.layoutManager else { return 0 }
        settle(tv)
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil).minY
    }

    private static func shown(_ t: String) -> String { "«" + t.replacingOccurrences(of: "\n", with: "⏎") + "»" }

    private static func caret(_ tv: MarkdownTextView, _ at: Int) { tv.setSelectedRange(NSRange(location: at, length: 0)) }

    private static func makePicture() -> URL? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("alvidinote-prueba-\(UUID().uuidString).png")
        return (try? data.write(to: url)) != nil ? url : nil
    }

    static func run() -> Never {
        picture = makePicture()
        check("Hay imagen de ejemplo para las pruebas", picture != nil)

        // — Símbolos escondidos —
        do {
            let tv = editor("Hola **negrita** fin")
            check("Negrita: sus símbolos se esconden", attr(tv, .mdHide, 5) != nil && attr(tv, .mdHide, 14) != nil)
            check("Negrita: las letras no se esconden", attr(tv, .mdHide, 7) == nil && attr(tv, .mdSpan, 7) == nil)
        }
        do {
            let tv = editor("ve a [sitio](https://x.es) ya")
            check("Enlace: el corchete y la dirección se esconden", attr(tv, .mdSpan, 5) != nil && attr(tv, .mdSpan, 12) != nil)
        }
        do {
            // Enlaces a otras páginas (el menú «@»): Markdown normal, «[Título](id.md)», que lleva a la página y no a una web.
            let tv = editor("ve a [Mi página](abc12345.md) ya")
            check("Enlace a página: el corchete y el id se esconden", attr(tv, .mdSpan, 5) != nil && attr(tv, .mdSpan, 15) != nil && attr(tv, .mdSpan, 7) == nil)
            check("Enlace a página: lleva a esa página", attr(tv, .link, 7).flatMap { PageRef.id(fromLink: $0) } == "abc12345")
            check("Enlace a página: se encuentra en un texto (y no las imágenes ni las webs)",
                  PageRef.targets(in: "a [x](abc12345.md) b ![i](../adjuntos/f.png) [w](https://x.es) [y](otra5678.md)") == ["abc12345", "otra5678"])
            check("Enlace a página: un título con corchetes no rompe el Markdown", PageRef.markdown(title: "a [b]", id: "abc12345") == "[a (b)](abc12345.md)")
            let renamed = PageRef.retitle("[Viejo](abc12345.md) y [otro texto](abc12345.md)", id: "abc12345", from: "Viejo", to: "Nuevo")
            check("Enlace a página: al renombrar cambia solo el que llevaba el nombre de antes",
                  renamed == "[Nuevo](abc12345.md) y [otro texto](abc12345.md)", shown(renamed))
        }
        do {
            // Fallo del 10 dic: anulados al principio de la línea, se comían el hueco de la línea de arriba.
            let tv = editor("**Hecho** ya")
            let font = attr(tv, .font, 0) as? NSFont
            check("Símbolos al principio de línea: se encogen, no se anulan",
                  attr(tv, .mdSpan, 0) != nil && attr(tv, .mdHide, 0) == nil && (font?.pointSize ?? 99) < 1,
                  "mdHide=\(attr(tv, .mdHide, 0) != nil) tamaño=\(font?.pointSize ?? -1)")
            check("Símbolos de cierre: se anulan", attr(tv, .mdHide, 7) != nil)
        }
        do {
            let tv = editor("Hola **negrita** fin")
            let before = NSAttributedString(attributedString: tv.textStorage!)
            tv.restyle()
            check("Dar estilo dos veces deja lo mismo", before.isEqual(to: tv.textStorage!))
        }
        do {
            // Al escribir solo se rehace el formato de las líneas tocadas: tiene que quedar igual que dado desde cero.
            let tv = editor("# Título\n- uno\n- uno\nHola **x** y [enlace](https://example.com)\n```\ncódigo\n```\nfin")
            func put(_ text: String, at location: Int) {
                caret(tv, location)
                tv.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            put("- uno\n", at: 9)
            put("zz ", at: 0)
            put("```\n", at: (tv.string as NSString).range(of: "código").location)
            let fresh = editor(tv.string)
            check("Formato recordado: igual que dado desde cero", NSAttributedString(attributedString: tv.textStorage!).isEqual(to: fresh.textStorage!),
                  "texto: \(tv.string.debugDescription)")
            let bold = (tv.string as NSString).range(of: "**x**")
            check("Formato recordado: los símbolos de abajo siguen escondidos", attr(tv, .mdHide, NSMaxRange(bold) - 1) != nil)
        }

        // — El cursor salta los símbolos —
        do {
            let tv = editor("Hola **x** y")
            caret(tv, 5); caret(tv, 6)
            check("Flecha derecha: salta los símbolos y una letra", tv.selectedRange().location == 8, "cursor en \(tv.selectedRange().location)")
            caret(tv, 7); caret(tv, 6)
            check("Flecha izquierda: salta los símbolos y una letra", tv.selectedRange().location == 4, "cursor en \(tv.selectedRange().location)")
        }

        // — Borrar sin romper el formato —
        do {
            let tv = editor("Hola **x** y")
            caret(tv, 7)
            tv.deleteBackward(nil)
            check("Borrar al principio de una negrita: quita la letra de antes", tv.string == "Hola**x** y", "«\(tv.string)»")
        }
        do {
            let tv = editor("a **b** c")
            caret(tv, 7)
            tv.deleteBackward(nil)
            check("Borrar la única letra de una negrita: desaparece entera", tv.string == "a  c", "«\(tv.string)»")
        }
        do {
            let tv = editor("**abcd** x")
            tv.setSelectedRange(NSRange(location: 4, length: 6))
            tv.deleteBackward(nil)
            check("Borrar una selección que pilla media negrita: no deja asteriscos sueltos", tv.string == "**ab**", "«\(tv.string)»")
        }
        do {
            let tv = editor("**abcd** x")
            tv.setSelectedRange(NSRange(location: 4, length: 6))
            tv.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("Escribir sobre una selección que pilla media negrita", tv.string == "**abZ**", "«\(tv.string)»")
        }
        do {
            func show(_ t: String) -> String { "«" + t.replacingOccurrences(of: "\n", with: "⏎") + "»" }
            let tv = editor("a\n---\nb")
            caret(tv, 6)
            tv.deleteBackward(nil)
            check("Borrar justo debajo de un separador: no se lo lleva, el cursor sube a él", tv.string == "a\n---\nb" && tv.selectedRange().location == 5, show(tv.string))
            tv.deleteBackward(nil)
            check("Borrar con el cursor en el separador: se lo lleva entero", tv.string == "a\nb", show(tv.string))
            let blank = editor("a\n---\n\nb")
            caret(blank, 6)
            blank.deleteBackward(nil)
            check("Borrar una línea vacía debajo de un separador: quita la línea y deja el separador", blank.string == "a\n---\nb", show(blank.string))
            let typed = editor("a\n---\nb")
            caret(typed, 5)
            typed.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("Escribir con el cursor en un separador: escribe debajo, la raya sigue", typed.string == "a\n---\nx\nb", show(typed.string))
        }

        // — Imágenes —
        if picture != nil {
            do {
                // Fallo del 10 dic: el texto de debajo se subía encima de la imagen si empezaba en negrita.
                let tv = editor("![a](img.png)\n**Texto**\nmás")
                let gap = lineTop(tv, 14) - lineTop(tv, 0)
                check("Imagen: el texto en negrita de debajo le deja su hueco", gap >= 90, "hueco de \(Int(gap)) puntos")
            }
            do {
                // Fallo del 10 dic: dos imágenes seguidas se pintaban una encima de otra.
                let tv = editor("![a](img.png)\n![b](img.png)\nfin")
                let first = lineTop(tv, 14) - lineTop(tv, 0), second = lineTop(tv, 28) - lineTop(tv, 14)
                check("Dos imágenes seguidas: cada una con su hueco", first >= 90 && second >= 90, "huecos de \(Int(first)) y \(Int(second)) puntos")
            }
            do {
                let tv = editor("uno\n![a](img.png)\ndos")
                check("Imagen: su línea de texto no se ve", ((attr(tv, .font, 6) as? NSFont)?.pointSize ?? 99) < 1)
                caret(tv, 8)
                check("Imagen: el cursor solo se pone detrás de ella", tv.selectedRange().location == 17, "cursor en \(tv.selectedRange().location)")
                tv.deleteBackward(nil)
                check("Imagen: borrar con el cursor detrás se la lleva entera", tv.string == "uno\ndos", "«\(tv.string.replacingOccurrences(of: "\n", with: "⏎"))»")
            }
            do {
                let tv = editor("uno\n![a](img.png)\ndos")
                caret(tv, 17)
                tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                check("Imagen: escribir detrás empieza una línea nueva", tv.string == "uno\n![a](img.png)\nx\ndos",
                      "«\(tv.string.replacingOccurrences(of: "\n", with: "⏎"))»")
            }
        }

        // Enlaces y tablas: lo que se arregló el 14 de diciembre.
        check("Enlace «localhost:5173»: se acepta, y sin https", LinkStore.normalized("localhost:5173")?.absoluteString == "http://localhost:5173",
              LinkStore.normalized("localhost:5173")?.absoluteString ?? "no se acepta")
        check("Enlace «zerolore.com»: lleva https", LinkStore.normalized("zerolore.com")?.absoluteString == "https://zerolore.com")
        check("Enlace «hola»: no es una web", LinkStore.normalized("hola") == nil)
        check("Tabla: el nombre de una columna no incluye su color", Tools.plain("{blue} **Rol**") == "Rol", "«\(Tools.plain("{blue} **Rol**"))»")
        do {
            let table = "| {blue} Rol | Nota |\n|---|---|\n| a | b |"
            let changed = (try? Tools.editTable(table, table: nil, row: "a", values: [("Nota", "uno\ndos")], add: false, remove: false).0) ?? "no encuentra la columna"
            check("Tabla: un salto de línea en una celda se guarda como <br>", changed.contains("uno<br>dos"), changed.replacingOccurrences(of: "\n", with: "⏎"))
            let byName = (try? Tools.editTable(table, table: nil, row: "b", values: [("Rol", "x")], add: true, remove: false).0) != nil
            check("Tabla: una columna con color se encuentra por su nombre", byName)
        }

        do {
            let week: [[String]] = [SimpleTable.weekdays.map { "{w:150} **\($0)**" }, [String](repeating: "", count: 7)]
            check("Semana en blanco: una tabla de lunes a domingo se reconoce como calendario", SimpleTable.isWeek(week))
            check("Semana en blanco: una tabla cualquiera no lo es", !SimpleTable.isWeek([["Unidad", "Coste"], ["a", "1"]]))
            let tall = SimpleTable.settingHeight("{blue} Pintar", 240)
            check("Semana en blanco: el alto de una fila se guarda en su primera celda sin tocar color ni texto",
                  SimpleTable.height(of: tall) == 240 && SimpleTable.split(tall).color == "blue" && SimpleTable.split(tall).text == "Pintar", tall)
            check("Semana en blanco: al escribir en la celda se conserva el alto",
                  SimpleTable.height(of: SimpleTable.compose(from: tall, color: nil, text: "Otra")) == 240)
            check("Semana en blanco: quitar el alto deja la celda como estaba", SimpleTable.settingHeight(tall, nil) == "{blue} Pintar")
        }

        // Escribir sin repintar la página (21 de diciembre): lo escrito llega al texto de la página, se guarda y se deshace
        // igual que antes, aunque la página ya no se rehaga en cada tecla.
        MainActor.assumeIsolated {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alvidinote-prueba-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let original = "Hola\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\nAdiós"
            guard let store = try? Store(root: folder), let page = try? store.create(title: "Prueba", content: original) else {
                check("Escribir: se crea la página de prueba", false)
                return
            }
            let doc = PageDoc()
            doc.load(store, page.meta.id)
            let box = SegmentList()
            box.list = Segments.parse(doc.content)
            guard let first = box.list.first, case .text = first else { check("Escribir: la página empieza con texto", false); return }
            doc.typing(lineBreak: false) { Segments.serialize(box.list) }
            box.list[0] = .text(id: first.id, "Hola mundo")
            doc.typing(lineBreak: false) { Segments.serialize(box.list) }
            box.list[0] = .text(id: first.id, "Hola mundo!")
            check("Escribir: el texto de la página lleva lo último escrito", doc.content.hasPrefix("Hola mundo!\n\n| a | b |"), shown(doc.content))
            doc.flush()
            let saved = (try? store.get(page.meta.id).content) ?? ""
            check("Escribir: al guardar va al archivo lo último escrito, con la tabla", saved.hasPrefix("Hola mundo!") && saved.contains("| 1 | 2 |") && saved.hasSuffix("Adiós\n"), shown(saved))
            doc.undo()
            check("Escribir: deshacer vuelve a como estaba antes de escribir", doc.content.trimmingCharacters(in: .newlines) == original, shown(doc.content))
            doc.redo()
            check("Escribir: rehacer vuelve a lo escrito", doc.content.hasPrefix("Hola mundo!"), shown(doc.content))
        }

        // Varios bloques a la vez (21 de diciembre): borrar, mover, duplicar, copiar y pegar líneas y bloques juntos.
        do {
            typealias K = PagePieces.Key
            let table = "| a | b |\n| --- | --- |\n| 1 | 2 |"
            let segs = Segments.parse("Uno\nDos\nTres\n\n" + table + "\n\nCuatro\nCinco")
            let t1 = segs[0].id, tab = segs[1].id, t2 = segs[2].id
            check("Varios bloques: la página de prueba son texto, tabla y texto", segs.count == 3 && !segs[1].isText, "\(segs.count) trozos")
            let gone = PagePieces.delete([K(seg: t1, line: 1), K(seg: tab, line: nil)], in: segs)
            check("Varios bloques: borrar una línea y la tabla junta lo que queda", Segments.serialize(gone) == "Uno\nTres\nCuatro\nCinco",
                  shown(Segments.serialize(gone)))
            let kept = PagePieces.delete([K(seg: t2, line: 1)], in: segs)
            check("Varios bloques: un texto que no cambia conserva su nombre (no se vuelve a montar)", kept.first?.id == t1 && kept.count == 3)
            if let moved = PagePieces.move([K(seg: t1, line: 0), K(seg: tab, line: nil)], before: K(seg: t2, line: 1), in: segs) {
                check("Varios bloques: mover una línea y la tabla juntas", Segments.serialize(moved.segs) == "Dos\nTres\nCuatro\nUno\n\n" + table + "\n\nCinco",
                      shown(Segments.serialize(moved.segs)))
                check("Varios bloques: lo movido sigue elegido", moved.keys.count == 2 && moved.keys.contains(K(seg: tab, line: nil)))
            } else {
                check("Varios bloques: mover una línea y la tabla juntas", false, "no se mueve")
            }
            let up = PagePieces.shift([K(seg: t2, line: 0)], by: -1, in: segs)
            check("Varios bloques: subir una línea la pasa por encima de la tabla",
                  up.map { Segments.serialize($0.segs) } == "Uno\nDos\nTres\nCuatro\n\n" + table + "\n\nCinco", up.map { shown(Segments.serialize($0.segs)) } ?? "no sube")
            let twice = PagePieces.duplicate([K(seg: t1, line: 2), K(seg: tab, line: nil)], in: segs)
            let ids = twice.segs.map(\.id)
            check("Varios bloques: duplicar copia la línea y la tabla debajo, con nombres nuevos",
                  Segments.serialize(twice.segs) == "Uno\nDos\nTres\n\n" + table + "\n\nTres\n\n" + table + "\n\nCuatro\nCinco" && Set(ids).count == ids.count
                    && twice.keys.count == 2, shown(Segments.serialize(twice.segs)))
            let md = PagePieces.markdown([K(seg: t1, line: 1), K(seg: t1, line: 2), K(seg: tab, line: nil)], in: segs)
            check("Varios bloques: copiar da el Markdown de lo elegido", md == "Dos\nTres\n\n" + table, shown(md))
            let pasted = PagePieces.paste(md, into: t2, range: NSRange(location: 6, length: 0), in: segs) ?? []
            check("Varios bloques: pegar parte el texto y deja la tabla montada en medio",
                  Segments.serialize(pasted) == "Uno\nDos\nTres\n\n" + table + "\n\nCuatro\nDos\nTres\n\n" + table + "\n\nCinco", shown(Segments.serialize(pasted)))
            check("Varios bloques: pegar texto sin bloques se deja al editor", PagePieces.paste("hola | adiós", into: t2, range: NSRange(location: 0, length: 0), in: segs) == nil)
            check("Varios bloques: una tabla pegada se reconoce como bloque", PagePieces.hasBlocks(table) && !PagePieces.hasBlocks("hola | adiós"))
            let turned = PagePieces.mapLines([K(seg: t1, line: 0), K(seg: tab, line: nil)], in: segs) { MarkdownTextView.turned($0, into: "# ") }
            check("Varios bloques: convertir en título cambia solo las líneas", Segments.serialize(turned.segs).hasPrefix("# Uno\nDos") && turned.keys.count == 2,
                  shown(Segments.serialize(turned.segs)))
            let all = Set(PagePieces.items(segs).map(\.key))
            let empty = PagePieces.delete(all, in: segs)
            check("Varios bloques: borrarlo todo deja la página vacía y lista para escribir", Segments.serialize(empty) == "" && empty.first?.isText == true)
        }

        // Elegir con un recuadro (21 de diciembre): qué toca el recuadro, arrastrar desde un texto y dónde cae lo llevado.
        do {
            typealias K = PagePieces.Key
            let table = "| a | b |\n| --- | --- |\n| 1 | 2 |"
            let segs = Segments.parse("Uno\nDos\n\n" + table + "\n\nTres")
            check("Recuadro: la página de prueba son texto, tabla y texto", segs.count == 3 && !segs[1].isText, "\(segs.count) trozos")
            if segs.count == 3 {
                let uno = K(seg: segs[0].id, line: 0), dos = K(seg: segs[0].id, line: 1), tab = K(seg: segs[1].id, line: nil), tres = K(seg: segs[2].id, line: 0)
                // Como se ven: dos líneas, un hueco, la tabla, otro hueco y la última línea.
                let spots = [
                    PieceSpot(key: uno, rect: CGRect(x: 0, y: 0, width: 600, height: 24)),
                    PieceSpot(key: dos, rect: CGRect(x: 0, y: 24, width: 600, height: 24)),
                    PieceSpot(key: tab, rect: CGRect(x: 6, y: 60, width: 500, height: 120)),
                    PieceSpot(key: tres, rect: CGRect(x: 0, y: 192, width: 600, height: 24)),
                ]
                check("Recuadro: elige lo que toca de arriba abajo, tabla incluida", PagePieces.touched(spots, top: 30, bottom: 100) == [dos, tab])
                check("Recuadro: dibujado de abajo arriba elige lo mismo", PagePieces.touched(spots, top: 100, bottom: 30) == [dos, tab])
                check("Recuadro: una raya sin altura elige la línea que cruza", PagePieces.touched(spots, top: 10, bottom: 10) == [uno])
                check("Recuadro: en el hueco entre un texto y la tabla no elige nada", PagePieces.touched(spots, top: 50, bottom: 57).isEmpty)
                check("Recuadro: de arriba abajo del todo lo elige todo", PagePieces.touched(spots, top: -20, bottom: 400) == [uno, dos, tab, tres])
                check("Arrastrar desde un texto: de la línea donde se pulsó hasta la tabla", PagePieces.sweep(spots, from: dos, to: 100) == [dos, tab])
                check("Arrastrar desde un texto: hacia arriba, hasta arriba del todo", PagePieces.sweep(spots, from: tres, to: -30) == [uno, dos, tab, tres])
                let lower = PagePieces.drop(spots, picked: [uno], at: 150)
                check("Llevar lo elegido: en la mitad de abajo de la tabla cae después de ella", lower.before == tres && lower.line > 180 && lower.line < 192)
                check("Llevar lo elegido: debajo de todo cae al final", PagePieces.drop(spots, picked: [uno], at: 500).before == nil)
                check("Llevar lo elegido: arriba del todo cae antes de lo primero que no se lleva", PagePieces.drop(spots, picked: [uno], at: -5).before == dos)
                if let moved = PagePieces.move([uno], before: lower.before, in: segs) {
                    check("Llevar lo elegido: la línea queda debajo de la tabla", Segments.serialize(moved.segs) == "Dos\n\n" + table + "\n\nUno\nTres",
                          shown(Segments.serialize(moved.segs)))
                }
                let gone = PagePieces.delete(Set(PagePieces.touched(spots, top: 30, bottom: 200)), in: segs)
                check("Recuadro y Borrar: quita lo elegido, tabla incluida", Segments.serialize(gone) == "Uno", shown(Segments.serialize(gone)))
            }
            // Lo que se quita con Borrar se lleva sus subpáginas y bases de datos, también las de dentro de un cubo.
            let mixed = Segments.parse("Texto\n\n<!-- cubo: Caja -->\n\n<!-- pagina:sub1 -->\n\n<!-- /cubo -->\n\n<!-- base:base1 -->\n\nFin")
            let blocks = Set(mixed.filter { !$0.isText }.map { K(seg: $0.id, line: nil) })
            check("Recuadro y Borrar: sabe qué subpáginas y bases de datos lleva lo elegido", Set(PagePieces.pageIds(blocks, in: mixed)) == ["sub1", "base1"],
                  PagePieces.pageIds(blocks, in: mixed).joined(separator: ", ") + " de \(mixed.count) trozos")
        }

        if let picture { try? FileManager.default.removeItem(at: picture) }
        print(failed == 0 ? "\nTodas las pruebas del editor pasan (\(passed))." : "\nFallan \(failed) de \(passed + failed) pruebas del editor.")
        // Después, las de los datos y el conector (DataTests.swift), con su propio recuento.
        let dataOK = DataTests.run()
        exit(failed == 0 && dataOK ? 0 : 1)
    }
}
