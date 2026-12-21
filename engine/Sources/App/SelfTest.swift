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

        if let picture { try? FileManager.default.removeItem(at: picture) }
        print(failed == 0 ? "\nTodas las pruebas del editor pasan (\(passed))." : "\nFallan \(failed) de \(passed + failed) pruebas del editor.")
        exit(failed == 0 ? 0 : 1)
    }
}
