import AppKit

/// Solo en la copia de pruebas (Edición › «Medir fluidez»): escribe sola en las páginas de prueba y cambia de una a
/// otra, y deja en su diario cuánto tarda cada tecla y cada página en verse. Cada texto se mide dos veces, con el camino
/// nuevo y con el de antes (cada tecla rehace la página entera), para comparar en el mismo Mac y en el mismo momento.
/// No toca nada fuera de «datos de prueba».
@MainActor
enum Bench {
    /// Con esto puesto, cada tecla va por el camino de antes: la página entera se rehace y se repinta.
    static var everyKeyRebuilds = false
    private static var running = false

    static func run(_ model: AppModel) {
        guard TestMode.on, !running else { return }
        running = true
        Task { @MainActor in
            Journal.log("Medir: empieza")
            for page in ["corta0001", "grande001"] where model.byId[page] != nil {
                await type(into: page, model: model, keys: 150, oldWay: false)
                await type(into: page, model: model, keys: 150, oldWay: true)
            }
            let hops = ["corta0001", "ejpagina01", "grande001", "ejeditor01", "ejbase0001"].filter { model.byId[$0] != nil }
            Journal.log("Medir: cambiar de página \(hops.count * 3) veces")
            for _ in 0..<3 {
                for id in hops {
                    model.route = .page(id)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }
            model.route = .home
            Journal.log("Medir: termina")
            running = false
        }
    }

    private static func type(into id: String, model: AppModel, keys: Int, oldWay: Bool) async {
        model.route = .page(id)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard let tv = firstText() else { Journal.log("Medir: no encuentro el texto de \(id)"); return }
        tv.window?.makeFirstResponder(tv)
        let ns = tv.string as NSString
        let firstBreak = ns.range(of: "\n").location
        tv.setSelectedRange(NSRange(location: firstBreak == NSNotFound ? ns.length : firstBreak, length: 0))
        try? await Task.sleep(nanoseconds: 300_000_000)
        everyKeyRebuilds = oldWay
        Journal.log("Medir: \(keys) teclas en \(id), " + (oldWay ? "camino de antes" : "camino nuevo"))
        let letters = Array("hola que tal esto va bien ")
        for k in 0..<keys {
            tv.insertText(String(letters[k % letters.count]), replacementRange: NSRange(location: NSNotFound, length: 0))
            try? await Task.sleep(nanoseconds: 45_000_000)
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        TypingTiming.flush()
        everyKeyRebuilds = false
    }

    // MARK: Elegir varios bloques

    /// Solo en la copia de pruebas (Edición › «Probar elegir varios bloques»): crea una página de prueba, elige líneas y
    /// una tabla por los mismos caminos que las flechas y Esc, y duplica, borra, sube, baja, mueve y pega. Cada paso deja
    /// en el diario si el texto de la página quedó como debía. No usa el portapapeles (es el de Alberto).
    static func pickTest(_ model: AppModel) {
        guard TestMode.on, !running, let store = model.store else { return }
        running = true
        Task { @MainActor in
            defer { running = false }
            let table = "| a | b |\n| --- | --- |\n| 1 | 2 |"
            let original = "Uno\nDos\nTres\n\n" + table + "\n\nCuatro\nCinco"
            guard let page = try? store.create(title: "Prueba de elegir varios", content: original) else {
                Journal.log("Elegir varios: ✗ no se crea la página de prueba")
                return
            }
            let id = page.meta.id
            model.refresh()
            model.route = .page(id)
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func content() -> String { ((try? store.get(id).content) ?? "").trimmingCharacters(in: .newlines) }
            func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                Journal.log("Elegir varios: " + (ok ? "✓ " : "✗ ") + name + (ok || detail.isEmpty ? "" : " — " + detail.replacingOccurrences(of: "\n", with: "⏎")))
            }
            await wait(1.5)
            var texts = pageTexts()
            guard texts.count >= 2, let pick = BlockPick.latest else {
                check("se ven los textos de la página", false, "\(texts.count) textos")
                return
            }
            Journal.log("Elegir varios: empieza (\(texts.count) textos)")
            texts[0].onPick?(.lines(1...1))
            await wait(0.6)
            check("Esc elige la línea donde está el cursor", pick.count == 1 && texts[0].pickedLines == IndexSet(integer: 1), "\(pick.count) elegidas")
            texts[texts.count - 1].onPick?(.extend(0))
            await wait(0.6)
            check("⇧+clic más abajo elige todo lo de en medio, tabla incluida", pick.count == 4, "\(pick.count) elegidas")
            Journal.log("Elegir varios: 5 segundos para ver cómo se pinta lo elegido")
            await wait(5)
            pick.act?(.duplicate)
            await wait(1.2)
            check("duplicar copia lo elegido debajo", content() == "Uno\nDos\nTres\n\n" + table + "\n\nCuatro\nDos\nTres\n\n" + table + "\n\nCuatro\nCinco" && pick.count == 4,
                  content())
            pick.act?(.delete)
            await wait(1.2)
            check("borrar quita lo elegido (las copias)", content() == original, content())
            texts = pageTexts()
            texts.first?.onPick?(.lines(0...0))
            pick.act?(.shift(1))
            await wait(1.2)
            check("bajar una línea", content().hasPrefix("Dos\nUno\nTres"), content())
            pick.act?(.shift(-1))
            await wait(1.2)
            check("subirla otra vez", content() == original, content())
            texts = pageTexts()
            texts.last?.onPick?(.lines(1...1))
            pick.act?(.shift(-1))
            pick.act?(.shift(-1))
            await wait(1.2)
            check("subir una línea por encima de la tabla", content() == "Uno\nDos\nTres\nCinco\n\n" + table + "\n\nCuatro", content())
            pick.act?(.clear)
            texts = pageTexts()
            if let first = texts.first, let last = texts.last, let key = last.segmentKey {
                first.onPick?(.lines(0...0))
                first.onPick?(.moveTo(key, 1))
                await wait(1.2)
                check("arrastrar lo elegido a otro texto", content() == "Dos\nTres\nCinco\n\n" + table + "\n\nCuatro\nUno", content())
            }
            pick.act?(.clear)
            texts = pageTexts()
            if let last = texts.last {
                last.onPasteBlocks?(table, NSRange(location: (last.string as NSString).length, length: 0))
                await wait(1.2)
                check("pegar una tabla la deja montada como tabla", content().hasSuffix("Cuatro\nUno\n\n" + table), content())
                let tables = Segments.parse(content()).filter { if case .table = $0 { return true }; return false }.count
                check("la página tiene ahora dos tablas", tables == 2, "\(tables)")
            }
            // Cómo se ve lo elegido con un título, una imagen, una lista y una tabla (para mirarlo, sin comprobar nada).
            pick.act?(.clear)
            let look = "Un párrafo normal arriba.\n\n# Un título grande\n\nTexto debajo del título.\n\n![ejemplo](../adjuntos/ejemplo.png)\n\n- Una viñeta\n- Otra viñeta\n\n" + table + "\n\nÚltima línea."
            if let other = try? store.create(title: "Elegir varios: aspecto", content: look) {
                model.refresh()
                model.route = .page(other.meta.id)
                await wait(1.5)
                let shown = pageTexts()
                if let first = shown.first, let last = shown.last, let latest = BlockPick.latest {
                    first.onPick?(.lines(0...0))
                    last.onPick?(.extend(last.string.components(separatedBy: "\n").count - 1))
                    await wait(0.6)
                    Journal.log("Elegir varios: aspecto con título, imagen, lista y tabla (\(latest.count) elegidas), 5 segundos")
                    await wait(5)
                    latest.act?(.clear)
                }
            }
            // El recuadro (21 de diciembre): dónde se ve cada pieza en la página de verdad y lo que elige un recuadro.
            BlockPick.latest?.act?(.clear)
            let boxed = "Uno\nDos\n\n" + table + "\n\nTres\nCuatro"
            if let other = try? store.create(title: "Elegir con un recuadro", content: boxed) {
                model.refresh()
                model.route = .page(other.meta.id)
                await wait(1.5)
                func boxContent() -> String { ((try? store.get(other.meta.id).content) ?? "").trimmingCharacters(in: .newlines) }
                if let latest = BlockPick.latest, let spots = latest.spots?() {
                    check("recuadro: se ve dónde está cada pieza (4 líneas y la tabla)", spots.count == 5, "\(spots.count)")
                    let ordered = zip(spots, spots.dropFirst()).allSatisfy { $0.rect.maxY <= $1.rect.minY + 0.5 } && spots.allSatisfy { $0.rect.height > 4 }
                    check("recuadro: las piezas van de arriba abajo sin pisarse", ordered,
                          spots.map { "\(Int($0.rect.minY))–\(Int($0.rect.maxY))" }.joined(separator: " "))
                    if let i = spots.firstIndex(where: { $0.key.line == nil }), i > 0, i + 1 < spots.count {
                        let tableSpot = spots[i]
                        let only = PagePieces.touched(spots, top: tableSpot.rect.midY - 5, bottom: tableSpot.rect.midY + 5)
                        check("recuadro: uno pequeño sobre la tabla elige solo la tabla", only == [tableSpot.key])
                        let around = PagePieces.touched(spots, top: spots[i - 1].rect.midY, bottom: spots[i + 1].rect.midY)
                        check("recuadro: de la línea de encima a la de debajo elige las tres cosas", around.count == 3, "\(around.count)")
                        latest.set(Set(around), anchor: nil)
                        Journal.log("Elegir varios: 3 segundos para ver lo elegido con el recuadro")
                        await wait(3)
                        latest.act?(.delete)
                        await wait(1.2)
                        check("recuadro y Borrar: quita lo elegido, tabla incluida", boxContent() == "Uno\nCuatro", boxContent())
                    }
                } else {
                    check("recuadro: la página abierta dice dónde está cada pieza", false)
                }
            }
            // Quitar con Borrar una subpágina y una base de datos (21 de diciembre): van al Archivo, no vuelven a salir
            // solas al final de la página y la página no salta arriba del todo.
            BlockPick.latest?.act?(.clear)
            if let host = try? store.create(title: "Quitar bases con lo elegido"),
               let base = try? store.create(title: "Diario de prueba", parent: host.meta.id, database: true),
               let sub = try? store.create(title: "Subpágina de prueba", parent: host.meta.id) {
                let lines = (1...40).map { "Línea \($0)" }.joined(separator: "\n")
                _ = try? store.update(host.meta.id) { $0.content = lines + "\n\n<!-- pagina:\(sub.meta.id) -->\n\n<!-- base:\(base.meta.id) -->\n\nFinal" }
                model.refresh()
                model.route = .page(host.meta.id)
                await wait(1.5)
                /// Cuánto se ha bajado en la página (0: arriba del todo).
                @MainActor func down() -> CGFloat? {
                    guard let scroll = pageTexts().first?.enclosingScrollView, let page = scroll.documentView else { return nil }
                    let clip = scroll.contentView.bounds
                    return page.isFlipped ? clip.minY : page.bounds.height - clip.maxY
                }
                if let scroll = pageTexts().first?.enclosingScrollView, let page = scroll.documentView {
                    let clip = scroll.contentView
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: page.isFlipped ? max(0, page.bounds.height - clip.bounds.height) : 0))
                    scroll.reflectScrolledClipView(clip)
                }
                await wait(0.8)
                if let latest = BlockPick.latest, let spots = latest.spots?(), let before = down() {
                    let blocks = spots.filter { $0.key.line == nil }
                    check("quitar bases: se ven la subpágina y la base de datos", blocks.count == 2, "\(blocks.count)")
                    latest.set(Set(blocks.map(\.key)), anchor: nil)
                    Journal.log("Elegir varios: 2 segundos para ver elegidas la subpágina y la base de datos")
                    await wait(2)
                    latest.act?(.delete)
                    await wait(2)
                    let content = (try? store.get(host.meta.id).content) ?? ""
                    check("quitar bases: no vuelven a salir solas en la página", !content.contains(base.meta.id) && !content.contains(sub.meta.id),
                          String(content.suffix(90)))
                    let archived = (try? store.get(base.meta.id).meta.archived) == true && (try? store.get(sub.meta.id).meta.archived) == true
                    check("quitar bases: la base de datos y la subpágina van al Archivo", archived)
                    let after = down() ?? 0
                    Journal.log("Elegir varios: bajada en la página antes de quitar \(Int(before)) pt, después \(Int(after)) pt")
                    check("quitar bases: la página no salta arriba del todo", before < 100 || after > 100, "\(Int(before)) → \(Int(after))")
                } else {
                    check("quitar bases: se ve la página bajada", false)
                }
            }
            Journal.log("Elegir varios: termina")
        }
    }

    /// Los textos de la página abierta, de arriba abajo.
    private static func pageTexts() -> [MarkdownTextView] {
        var found: [MarkdownTextView] = []
        func collect(_ view: NSView) {
            if let text = view as? MarkdownTextView, text.isEditable, text.segmentKey != nil, !text.isHiddenOrHasHiddenAncestor { found.append(text) }
            for sub in view.subviews { collect(sub) }
        }
        for window in NSApp.windows where window.isVisible { if let root = window.contentView { collect(root) } }
        return found.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// El primer texto de la página abierta (el de más arriba).
    private static func firstText() -> MarkdownTextView? {
        var found: [MarkdownTextView] = []
        func collect(_ view: NSView) {
            if let text = view as? MarkdownTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor { found.append(text) }
            for sub in view.subviews { collect(sub) }
        }
        // La ventana puede estar en otro escritorio y la app sin estar delante: se mira en todas sus ventanas abiertas.
        for window in NSApp.windows where window.isVisible { if let root = window.contentView { collect(root) } }
        return found.max(by: { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY })
    }
}
