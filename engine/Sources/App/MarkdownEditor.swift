import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Editor nativo: guarda Markdown tal cual y lo muestra con formato (títulos, listas, tareas, citas, código, imágenes).
/// Escribe «/» al principio de una línea para insertar bloques.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    /// Cambia para forzar recargar el texto desde fuera (p. ej. si una IA editó la página).
    var reloadToken: Int
    var resolveImage: (String) -> URL?
    var saveImage: (Data, String) -> String?
    var onInsertBlock: ((EmbedKind, Int) -> Void)? = nil
    var onMoveOut: ((String, Int) -> Void)? = nil
    /// Con la página bloqueada el texto se puede leer y seleccionar, pero no cambiar.
    var editable = true
    /// El hueco para escribir antes del primer bloque de la página: vacío y sin el cursor dentro se queda
    /// en una franja fina, para que el primer bloque suba hasta el título (como en Notion). Al pulsarla se abre.
    var compactWhenEmpty = false
    /// Borrar en un trozo de texto ya vacío (un hueco entre dos bloques): quien lo monta decide si lo quita.
    var onDeleteEmpty: (() -> Void)? = nil
    /// Carpetas, archivos o programas soltados aquí desde el Finder: quien lo monta los pone como enlaces.
    var onDropFiles: (([URL]) -> Void)? = nil
    /// Qué trozo de la página es este texto: así un bloque arrastrado puede soltarse entre dos de sus líneas.
    var segmentKey: UUID? = nil
    /// Si se da, cada tecla llega aquí en vez de por `text`: (el texto, si ha cambiado de alto). Quien lo monta puede así
    /// no repintar nada mientras el texto no cambie de alto.
    var onType: ((String, Bool) -> Void)? = nil
    /// Elegir varias líneas (y bloques) a la vez: lo que se pide desde las flechas de las líneas o con Esc.
    var onPick: ((PickRequest) -> Void)? = nil
    /// Pegar Markdown que lleva bloques (una tabla, una subpágina…): (lo pegado, dónde). Quien lo monta los coloca.
    var onPasteBlocks: ((String, NSRange) -> Void)? = nil
    /// Si hay más página por encima y por debajo de este texto: seleccionando hacia allí se pasa a elegir bloques.
    var sweepUp = false
    var sweepDown = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MarkdownTextView {
        let tv = MarkdownTextView.make()
        tv.delegate = context.coordinator
        tv.resolveImage = resolveImage
        tv.saveImage = saveImage
        tv.onInsertBlock = onInsertBlock
        tv.onMoveOut = onMoveOut
        tv.onDeleteEmpty = onDeleteEmpty
        tv.onDropFiles = onDropFiles
        tv.segmentKey = segmentKey
        tv.onPick = onPick
        tv.onPasteBlocks = onPasteBlocks
        tv.sweepUp = sweepUp
        tv.sweepDown = sweepDown
        tv.setMarkdown(text)
        tv.isEditable = editable
        tv.compactWhenEmpty = compactWhenEmpty
        context.coordinator.lastToken = reloadToken
        return tv
    }

    func updateNSView(_ tv: MarkdownTextView, context: Context) {
        context.coordinator.parent = self
        tv.resolveImage = resolveImage
        tv.saveImage = saveImage
        tv.onInsertBlock = onInsertBlock
        tv.onMoveOut = onMoveOut
        tv.onDeleteEmpty = onDeleteEmpty
        tv.onDropFiles = onDropFiles
        tv.segmentKey = segmentKey
        tv.onPick = onPick
        tv.onPasteBlocks = onPasteBlocks
        tv.sweepUp = sweepUp
        tv.sweepDown = sweepDown
        if tv.isEditable != editable { tv.isEditable = editable }
        if tv.compactWhenEmpty != compactWhenEmpty { tv.compactWhenEmpty = compactWhenEmpty; tv.invalidateIntrinsicContentSize() }
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            if tv.string != text { tv.setMarkdown(text) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: MarkdownTextView, context: Context) -> CGSize? {
        // Sin un ancho concreto (SwiftUI tanteando), se contesta con el ancho que ya tiene esta vista o, si aún no
        // se ha colocado, con el del último texto colocado: casi siempre es el suyo, y así no se compone dos veces.
        let floor: CGFloat = 160
        var width: CGFloat = MarkdownTextView.knownWidth
        if tv.bounds.width >= floor { width = tv.bounds.width }
        if let asked = proposal.width, asked.isFinite, asked >= floor { width = asked }
        let size = CGSize(width: width, height: tv.height(forWidth: width))
        // Lo que se le dice a la página para cada ancho: al escribir se compara con esto para saber si hay que recolocarla.
        tv.told[Int((width * 2).rounded())] = size.height
        return size
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        var lastToken = 0
        init(_ p: MarkdownEditor) { parent = p }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? MarkdownTextView else { return }
            TypingTiming.keystroke()
            let begun = CACurrentMediaTime()
            tv.restyle()
            // ¿Ha cambiado de alto? Solo entonces hay que recolocar lo que hay debajo en la página.
            var reshaped: Bool
            let width: CGFloat = tv.bounds.width
            if width >= 160, let before = tv.told[Int((width * 2).rounded())] {
                reshaped = abs(tv.height(forWidth: width) - before) > 0.5
            } else {
                reshaped = true
            }
            if Bench.everyKeyRebuilds { reshaped = true }
            if reshaped { tv.invalidateIntrinsicContentSize() }
            let styled = CACurrentMediaTime()
            // Una copia propia del texto: comparar y contar sobre ella es mucho más rápido que sobre el del editor.
            var text = tv.string
            text.makeContiguousUTF8()
            if let onType = parent.onType { onType(text, reshaped) } else { parent.text = text }
            TypingTiming.parts(styling: styled - begun, page: CACurrentMediaTime() - styled)
        }
    }
}

final class MarkdownTextView: NSTextView {
    var resolveImage: ((String) -> URL?)?
    var saveImage: ((Data, String) -> String?)?
    var onInsertBlock: ((EmbedKind, Int) -> Void)?
    /// Una línea arrastrada fuera de este trozo de texto: (la línea, -1 hacia arriba / 1 hacia abajo).
    var onMoveOut: ((String, Int) -> Void)?
    private var imageCache: [String: NSImage] = [:]
    var compactWhenEmpty = false
    var onDeleteEmpty: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?
    var onPick: ((PickRequest) -> Void)?
    var onPasteBlocks: ((String, NSRange) -> Void)?
    /// Las líneas de este texto que están elegidas como bloques (se pintan con un fondo verde suave).
    var pickedLines = IndexSet() {
        didSet { if pickedLines != oldValue { needsDisplay = true } }
    }
    /// Lo elegido ahora en la página: un texto que aparece después (al rehacerse la página) se pinta ya con ello.
    private static var picked: Set<PagePieces.Key> = []

    /// Pinta en cada texto de la página las líneas elegidas.
    static func showPicked(_ keys: Set<PagePieces.Key>) {
        picked = keys
        for view in live.allObjects { view.takePicked() }
    }

    /// La línea donde está el cursor.
    var caretLine: Int { lineIndex(at: selectedRange().location) }

    /// Pone el cursor al final de una línea de un texto de la página.
    static func focus(segment: UUID, line: Int) {
        guard let view = live.allObjects.first(where: { $0.segmentKey == segment && $0.window != nil }) else { return }
        view.window?.makeFirstResponder(view)
        let next = line + 1 < view.lines.count ? view.lineStart(line + 1) - 1 : (view.string as NSString).length
        view.setSelectedRange(NSRange(location: max(0, next), length: 0))
    }

    /// ¿El clic cae en la columna del «+» y la flecha de alguna línea de un texto de la página?
    static func gutterHit(_ event: NSEvent) -> Bool {
        live.allObjects.contains { view in
            guard view.window === event.window, view.segmentKey != nil, !view.isHiddenOrHasHiddenAncestor else { return false }
            let p = view.convert(event.locationInWindow, from: nil)
            return view.bounds.contains(p) && view.visibleRect.contains(p) && p.x < gutter - 2
        }
    }

    /// Los textos de una página (por sus nombres) que se ven en esa ventana.
    static func pageViews(_ keys: Set<UUID>, in window: NSWindow) -> [MarkdownTextView] {
        live.allObjects.filter { view in
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor, let key = view.segmentKey else { return false }
            return keys.contains(key)
        }
    }

    /// Dónde está cada línea, de lado a lado de la vista (para elegirlas con un recuadro). Cada una llega hasta donde
    /// empieza la siguiente: así una imagen cuenta como parte de su línea.
    func lineBands() -> [(line: Int, rect: NSRect)] {
        let count = lines.count
        var tops: [CGFloat] = []
        tops.reserveCapacity(count)
        for i in 0..<count { tops.append(rectForLine(i)?.minY ?? tops.last ?? textContainerInset.height) }
        let bottom = bounds.height - textContainerInset.height
        return (0..<count).map { i in
            let top = tops[i]
            let next = i + 1 < count ? tops[i + 1] : max(bottom, top + 1)
            return (i, NSRect(x: 0, y: top, width: bounds.width, height: max(1, next - top)))
        }
    }

    private func takePicked() {
        guard let key = segmentKey else { return }
        let lines = Self.picked.isEmpty ? IndexSet() : IndexSet(Self.picked.filter { $0.seg == key }.compactMap(\.line))
        if pickedLines != lines { pickedLines = lines }
    }

    // MARK: Soltar cosas del Finder

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .tiff, .png] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// Lo que se arrastra no siempre es un archivo: la miniatura de una captura de pantalla o una foto de otro programa
    /// llegan como «promesa» de archivo, y una imagen de una web, como la imagen suelta.
    private func promises(_ sender: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver]) ?? []
    }

    private func carriesImage(_ sender: NSDraggingInfo) -> Bool {
        !promises(sender).isEmpty || sender.draggingPasteboard.availableType(from: [.tiff, .png]) != nil
    }

    /// El hueco entre líneas más cercano al ratón: ahí caerá lo que se suelte.
    private func dropGap(_ sender: NSDraggingInfo) -> Int {
        let p = convert(sender.draggingLocation, from: nil)
        guard let i = lineIndex(atPoint: p), let r = rectForLine(i) else { return lines.count }
        // Una imagen ocupa el hueco de debajo de su línea: sobre su mitad de abajo, se suelta después de ella.
        let bottom = images.first { lineIndex(at: $0.range.location) == i }.map { r.maxY + $0.size.height + 16 } ?? r.maxY
        return p.y > (r.minY + bottom) / 2 ? i + 1 : i
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Chivato para cuando arrastrar algo «no hace nada»: qué clase de cosa llega (solo sus tipos, nunca su contenido)
        // y si el texto la va a aceptar.
        let names: [String] = (sender.draggingPasteboard.types ?? []).map { $0.rawValue }.filter { !$0.hasPrefix("dyn.") }
        let kinds: String = names.prefix(8).joined(separator: ", ")
        let taken: Bool = isEditable && (!droppedFiles(sender).isEmpty || carriesImage(sender))
        var verdict: String = "la página está bloqueada"
        if isEditable { verdict = taken ? "lo acepta" : "no es archivo ni imagen" }
        Journal.log("Arrastre sobre el texto: \(verdict) [\(kinds)]")
        guard isEditable, !droppedFiles(sender).isEmpty || carriesImage(sender) else { return super.draggingEntered(sender) }
        // La raya verde enseña desde el primer momento dónde va a caer.
        dropBoundary = dropGap(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditable, !droppedFiles(sender).isEmpty || carriesImage(sender) else { return super.draggingUpdated(sender) }
        dropBoundary = dropGap(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropBoundary = nil
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropBoundary = nil
        super.draggingEnded(sender)
    }

    /// Guarda la imagen con los datos y la pone en el texto, en su propia línea, a la altura de `at`.
    @discardableResult
    private func placeImage(_ data: Data, name: String, at: Int) -> Bool {
        guard let path = saveImage?(data, name) else { return false }
        let ns = string as NSString
        // Siempre entre líneas, nunca partiendo una por la mitad: `at` es el hueco (0 = antes de la primera línea).
        let label = (name as NSString).deletingPathExtension
        let count = lines.count
        let text: String, range: NSRange
        if at >= count {
            text = (ns.length == 0 || ns.hasSuffix("\n") ? "" : "\n") + "![\(label)](\(path))\n"
            range = NSRange(location: ns.length, length: 0)
        } else {
            text = "![\(label)](\(path))\n"
            range = NSRange(location: lineStart(max(0, at)), length: 0)
        }
        guard shouldChangeText(in: range, replacementString: text) else { return false }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        return true
    }

    /// Una imagen soltada se pone como imagen; una carpeta, un archivo o un programa, como enlace a él.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = droppedFiles(sender)
        var at = dropGap(sender)
        dropBoundary = nil
        guard isEditable else { return super.performDragOperation(sender) }
        if files.isEmpty {
            let waiting = promises(sender)
            if !waiting.isEmpty {
                // El otro programa escribe el archivo en una carpeta de paso; de ahí se copia a los datos.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alvidinote-" + UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for promise in waiting {
                    promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { [weak self] url, error in
                        guard let self, error == nil, let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                        if self.placeImage(data, name: url.lastPathComponent, at: at) { at += 1 }
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                Journal.log("Texto: imagen arrastrada desde otro programa")
                return true
            }
            if let image = NSImage(pasteboard: sender.draggingPasteboard), let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                Journal.log("Texto: imagen arrastrada (suelta, sin archivo)")
                return placeImage(png, name: "imagen.png", at: at)
            }
            return super.performDragOperation(sender)
        }
        var links: [URL] = []
        var placed = 0, unreadable = 0
        defer { Journal.log("Texto: se sueltan \(files.count) archivos: \(placed) imágenes puestas, \(unreadable) que no se han podido leer o guardar, \(links.count) como enlace") }
        for url in files {
            let isImage = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
            if isImage {
                // Varias imágenes a la vez quedan una debajo de otra, en el orden en que venían.
                guard let data = try? Data(contentsOf: url) else { unreadable += 1; continue }
                if placeImage(data, name: url.lastPathComponent, at: at) { at += 1; placed += 1 } else { unreadable += 1 }
            } else {
                links.append(url)
            }
        }
        if !links.isEmpty { onDropFiles?(links) }
        return true
    }
    private var images: [(range: NSRange, url: URL, size: CGSize)] = []
    /// El ancho con el que se calculó por última vez el tamaño de las imágenes.
    private var styledWidth: CGFloat = 0
    private var checkboxes: [(range: NSRange, checked: Bool)] = []
    private var decor = MarkdownStyler.Decorations()
    private var lastWidth: CGFloat = 0
    /// El alto que se le ha dicho a la página para cada ancho (en medios puntos). Con el del ancho que tiene ahora se sabe
    /// si una tecla le cambia el alto y hay que recolocar lo de debajo.
    var told: [Int: CGFloat] = [:]
    /// El ancho con el que se colocó por última vez un texto cualquiera: sirve de primera apuesta para el siguiente.
    static var knownWidth: CGFloat = 680
    /// Alturas ya medidas con el texto tal como está (por ancho). Abrir una página pregunta varias veces la misma
    /// altura; componer el texto cada vez era lo que más tardaba al cambiar de página.
    private var measured: [Int: CGFloat] = [:]
    private var activeLine: NSRange?
    private var focused = false
    private let hider = GlyphHider()
    /// Apunta qué parte del texto cambia, para dar formato solo ahí.
    fileprivate let edits = EditTracker()

    /// Con «defaults write com.alvidinote.app depurar -bool YES» se apuntan los clics en build/app.log.
    static let bodySize: CGFloat = 16
    /// Margen izquierdo donde aparecen el «+» y el asa ⋮⋮ de cada línea.
    static let gutter: CGFloat = 46
    /// Hasta aquí llega el «+»; a su derecha está el asa.
    private static let plusEdge: CGFloat = 23

    /// Pone el cursor al principio del primer trozo de texto de la página que hay en la ventana (el de más arriba).
    static func focusFirst() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let root = window.contentView else { return }
        var found: [MarkdownTextView] = []
        func collect(_ view: NSView) {
            if let text = view as? MarkdownTextView, text.isEditable, !text.isHiddenOrHasHiddenAncestor { found.append(text) }
            view.subviews.forEach(collect)
        }
        collect(root)
        guard let top = found.max(by: { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }) else { return }
        window.makeFirstResponder(top)
        top.setSelectedRange(NSRange(location: 0, length: 0))
    }

    static func make() -> MarkdownTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 680, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let tv = MarkdownTextView(frame: NSRect(x: 0, y: 0, width: 680, height: 200), textContainer: container)
        layout.delegate = tv.hider
        storage.delegate = tv.edits
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: MarkdownTextView.gutter, height: 6)
        tv.font = .systemFont(ofSize: bodySize)
        tv.textColor = .labelColor
        tv.insertionPointColor = Theme.greenNS
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.linkTextAttributes = [.foregroundColor: Theme.greenNS, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        tv.typingAttributes = MarkdownStyler.base
        return tv
    }

    func setMarkdown(_ md: String) {
        let sel = selectedRange()
        string = md
        cachedLength = -1
        restyle()
        setSelectedRange(NSRange(location: min(sel.location, (md as NSString).length), length: 0))
        undoManager?.removeAllActions()
        invalidateIntrinsicContentSize()
    }

    /// Vuelve a dar formato. La línea donde está el cursor muestra el Markdown tal cual; el resto se ve limpio, como en Notion.
    func restyle() {
        guard let storage = textStorage else { return }
        measured.removeAll()
        let width = max(200, (textContainer?.size.width ?? 680))
        styledWidth = width
        let ns = string as NSString
        activeLine = focused ? ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0)) : nil
        let result = MarkdownStyler.apply(storage, maxImageWidth: width, activeLine: activeLine,
                                          selection: focused ? selectedRange() : nil, memory: edits.memory,
                                          loadImage: { [weak self] path in self?.image(for: path) })
        images = result.images
        checkboxes = result.checkboxes
        decor = result.decor
        typingAttributes = MarkdownStyler.base
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focused = true; DispatchQueue.main.async { [weak self] in self?.restyle(); Self.live.allObjects.forEach { $0.redrawGutter() } } }
        if ok, compactWhenEmpty { invalidateIntrinsicContentSize() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok, FormatBar.shared.owner === self { FormatBar.shared.hide() }
        if ok { PagePicker.shared.hide(ifOwner: self) }
        if ok { focused = false; DispatchQueue.main.async { [weak self] in self?.restyle(); Self.live.allObjects.forEach { $0.redrawGutter() } } }
        if ok, compactWhenEmpty { invalidateIntrinsicContentSize() }
        return ok
    }

    private var lastInlineKey = ""
    private var lastCaret = 0
    private var lastSelection = NSRange(location: 0, length: 0)
    private var typing = false

    // MARK: Símbolos escondidos (negrita, cursiva, enlace…): el cursor los salta y borrar no los rompe

    /// El rectángulo de la imagen que hay en la línea `line` (si es una imagen).
    private func imageRect(line: Int) -> NSRect? {
        guard let i = images.firstIndex(where: { lineIndex(at: $0.range.location) == line }) else { return nil }
        let rects = imageRects()
        return i < rects.count ? rects[i].rect : nil
    }

    /// La imagen sobre la que está el ratón: enseña su botón de quitar.
    private var hoverImage: Int? { didSet { if hoverImage != oldValue { needsDisplay = true } } }

    /// El botón ✕ de la esquina de una imagen.
    private func closeBadge(_ image: NSRect) -> NSRect { NSRect(x: image.maxX - 30, y: image.minY + 8, width: 22, height: 22) }

    /// La línea de una imagen (sin su salto) si `location` cae en ella.
    private func imageLine(at location: Int) -> NSRange? {
        images.first { location >= $0.range.location && location <= NSMaxRange($0.range) }?.range
    }

    /// Quita del texto una imagen entera, con su salto de línea.
    private func removeImage(_ line: NSRange) {
        let ns = string as NSString
        var range = line
        if NSMaxRange(range) < ns.length { range.length += 1 } else if range.location > 0 { range = NSRange(location: range.location - 1, length: range.length + 1) }
        guard shouldChangeText(in: range, replacementString: "") else { return }
        textStorage?.replaceCharacters(in: range, with: "")
        didChangeText()
        setSelectedRange(NSRange(location: min(range.location, (string as NSString).length), length: 0))
    }

    /// El trozo con formato al que pertenece el símbolo escondido que hay en `index` (si lo hay).
    private func markSpan(at index: Int) -> NSRange? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              let span = (storage.attribute(.mdSpan, at: index, effectiveRange: nil) as? NSValue)?.rangeValue else { return nil }
        // Va apuntado desde el principio de su línea (así no cambia al escribir más arriba).
        let start = (storage.string as NSString).lineRange(for: NSRange(location: index, length: 0)).location
        return NSRange(location: start + span.location, length: span.length)
    }

    /// Saca `index` de en medio de una tira de símbolos escondidos, hacia delante o hacia atrás.
    private func outOfMarks(_ index: Int, forward: Bool) -> Int {
        var i = index
        guard markSpan(at: i - 1) != nil, markSpan(at: i) != nil else { return i }
        if forward { while markSpan(at: i) != nil { i += 1 } } else { while markSpan(at: i - 1) != nil { i -= 1 } }
        return i
    }

    /// Dónde se queda el cursor al ir a `caret`: si viene de un paso de flecha y lo que pisa es un símbolo escondido,
    /// salta la tira entera y una letra más, para que la pulsación se vea.
    private func settle(caret: Int, from old: Int) -> Int {
        // Mientras se escribe, el cursor avanza por lo que se teclea, no por una flecha: no hay nada que saltar.
        if typing { return caret }
        let length = (string as NSString).length
        if caret == old + 1, markSpan(at: old) != nil {
            var i = caret
            while markSpan(at: i) != nil { i += 1 }
            if i < length, (string as NSString).character(at: i) != 10 { i = NSMaxRange((string as NSString).rangeOfComposedCharacterSequence(at: i)) }
            return min(i, length)
        }
        if caret == old - 1, markSpan(at: caret) != nil {
            var i = caret
            while markSpan(at: i - 1) != nil { i -= 1 }
            if i > 0, (string as NSString).character(at: i - 1) != 10 { i = (string as NSString).rangeOfComposedCharacterSequence(at: i - 1).location }
            return max(i, 0)
        }
        return outOfMarks(caret, forward: true)
    }

    /// ¿Hay símbolos escondidos dentro de `range` o pegados a él?
    private func touchesMarks(_ range: NSRange) -> Bool {
        let length = (string as NSString).length
        var i = max(0, range.location - 1)
        while i < min(length, NSMaxRange(range) + 1) { if markSpan(at: i) != nil { return true }; i += 1 }
        return false
    }

    /// Borra `range` sin romper el formato: los símbolos de un trozo que solo se borra en parte se quedan,
    /// y el trozo que se queda sin letras desaparece con sus símbolos. Deja el cursor donde corresponde a `caret`.
    private func eraseKeepingMarks(_ range: NSRange, caret: Int) {
        guard let storage = textStorage else { return }
        var doomed = IndexSet()
        var i = range.location
        while i < NSMaxRange(range) {
            if let span = markSpan(at: i) {
                if range.location <= span.location, NSMaxRange(span) <= NSMaxRange(range) { doomed.insert(i) }
            } else { doomed.insert(i) }
            i += 1
        }
        guard !doomed.isEmpty else { return }
        var grew = true
        while grew {
            grew = false
            var spans: [NSRange] = []
            for piece in doomed.rangeView {
                if let s = markSpan(at: piece.lowerBound - 1) { spans.append(s) }
                if let s = markSpan(at: piece.upperBound) { spans.append(s) }
            }
            for span in spans where NSMaxRange(span) <= storage.length {
                let all = span.location..<NSMaxRange(span)
                if all.allSatisfy({ doomed.contains($0) || markSpan(at: $0) != nil }), !doomed.contains(integersIn: all) {
                    doomed.insert(integersIn: all)
                    grew = true
                }
            }
        }
        let pieces = doomed.rangeView.map { NSRange(location: $0.lowerBound, length: $0.count) }
        guard shouldChangeText(inRanges: pieces.map { NSValue(range: $0) }, replacementStrings: pieces.map { _ in "" }) else { return }
        storage.beginEditing()
        for piece in pieces.reversed() { storage.replaceCharacters(in: piece, with: "") }
        storage.endEditing()
        didChangeText()
        let at = caret - doomed.count(in: 0..<max(0, caret))
        restyle()
        lastCaret = at
        setSelectedRange(NSRange(location: at, length: 0))
    }

    /// Qué trozos con formato (negrita, enlace…) toca ahora el cursor: si cambia, hay que volver a dibujar.
    private func inlineKey() -> String {
        let ns = string as NSString
        let sel = selectedRange()
        guard focused, sel.location <= ns.length else { return "" }
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        var key = ""
        for rx in [MarkdownStyler.code, MarkdownStyler.bold, MarkdownStyler.italic, MarkdownStyler.strike, MarkdownStyler.link] {
            for m in rx.matches(in: string, range: line) where sel.location <= NSMaxRange(m.range) && NSMaxRange(sel) >= m.range.location {
                key += "\(m.range.location),\(m.range.length);"
            }
        }
        return key
    }

    private static let hiddenPrefix = try! NSRegularExpression(pattern: #"^(\s*)(#{1,6} |[-*+] \[[ xX]\] |[-*+] |> )"#)

    /// El símbolo de bloque escondido al principio de la línea donde cae `location` («# », «- », «> »…).
    private func prefixZone(at location: Int) -> NSRange? {
        let ns = string as NSString
        guard location <= ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        let line = ns.substring(with: lineRange)
        guard let m = Self.hiddenPrefix.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        return NSRange(location: lineRange.location + m.range(at: 2).location, length: m.range(at: 2).length)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        var ranges = ranges
        // El cursor no se mete dentro de un símbolo escondido: salta al texto o a la línea de arriba.
        if !stillSelecting, ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0,
           let zone = prefixZone(at: r.location), r.location >= zone.location, r.location < NSMaxRange(zone) {
            let lineStart = (string as NSString).lineRange(for: NSRange(location: r.location, length: 0)).location
            let goingLeft = lastCaret == NSMaxRange(zone) && lineStart > 0 && zone.location == lineStart
            ranges = [NSValue(range: NSRange(location: goingLeft ? lineStart - 1 : NSMaxRange(zone), length: 0))]
        }
        // Los símbolos escondidos de negrita, enlace… se saltan de una vez: cada pulsación de flecha mueve el cursor a la vista.
        if !stillSelecting, ranges.count == 1, let r = ranges.first?.rangeValue {
            if r.length == 0 {
                var at = settle(caret: r.location, from: lastCaret)
                // En la línea de una imagen el cursor solo tiene un sitio: detrás de ella. Yendo hacia atrás, pasa a la línea de arriba.
                if let image = imageLine(at: at), at != NSMaxRange(image) {
                    at = lastCaret == NSMaxRange(image) && at < lastCaret && image.location > 0 ? image.location - 1 : NSMaxRange(image)
                }
                if imageLine(at: at) != nil || imageLine(at: lastCaret) != nil { needsDisplay = true }
                ranges = [NSValue(range: NSRange(location: at, length: 0))]
            } else if lastSelection.length > 0 || lastSelection.location == r.location || lastSelection.location == NSMaxRange(r) {
                // Al alargar la selección con ⇧ y las flechas, el extremo que se mueve tampoco se queda a medias.
                var a = r.location, b = NSMaxRange(r)
                if a != lastSelection.location, a != NSMaxRange(lastSelection) { a = outOfMarks(a, forward: a > lastSelection.location) }
                if b != NSMaxRange(lastSelection), b != lastSelection.location { b = outOfMarks(b, forward: b > NSMaxRange(lastSelection)) }
                if a <= b { ranges = [NSValue(range: NSRange(location: a, length: b - a))] }
            }
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Seleccionando con el ratón: ¿ha salido ya de este texto hacia otro bloque?
        guard !stillSelecting else { checkSweep(NSApp.currentEvent); return }
        lastCaret = selectedRange().location
        lastSelection = selectedRange()
        updateFormatBar()
        PagePicker.shared.follow(self)
        redrawGutter()
        guard focused else { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        if line != activeLine { DispatchQueue.main.async { [weak self] in self?.restyleIfLineMoved() } }
    }

    /// Al escribir, el formato ya se ha rehecho con el texto nuevo: solo hace falta otra vez si el cursor ha cambiado de línea.
    private func restyleIfLineMoved() {
        guard focused else { restyle(); return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        if line != activeLine { restyle() }
    }

    /// Borrar al principio de un título, una lista o una cita lo convierte en texto normal.
    override func deleteForward(_ sender: Any?) {
        if string.isEmpty, let onDeleteEmpty { onDeleteEmpty(); return }
        let sel = selectedRange()
        // Con una imagen elegida (el cursor está en ella), «suprimir» también se la lleva entera.
        if sel.length == 0, let image = imageLine(at: sel.location) { removeImage(image); return }
        if sel.length > 0 {
            if touchesMarks(sel) { eraseKeepingMarks(sel, caret: sel.location); return }
        } else {
            var at = sel.location
            while markSpan(at: at) != nil { at += 1 }
            let ns = string as NSString
            if at < ns.length {
                let target = ns.rangeOfComposedCharacterSequence(at: at)
                if touchesMarks(target) { eraseKeepingMarks(target, caret: sel.location); return }
            } else if at != sel.location { return }
        }
        super.deleteForward(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        // Borrar en un hueco vacío entre dos bloques lo quita, como en Notion.
        if string.isEmpty, let onDeleteEmpty { onDeleteEmpty(); return }
        var sel = selectedRange()
        if sel.length == 0 {
            // Al principio del todo de un texto no hay nada que borrar: el cursor pasa al final del texto de arriba,
            // en vez de quedarse parado (como en Notion).
            var top = sel.location
            while markSpan(at: top - 1) != nil { top -= 1 }
            let onPrefix: Bool = prefixZone(at: sel.location).map { sel.location == NSMaxRange($0) } ?? false
            if top == 0, !onPrefix, focusNeighbour(above: true) { return }
        }
        if sel.length == 0 {
            // Con el cursor detrás de una imagen, borrar se la lleva entera.
            if let image = imageLine(at: sel.location), sel.location == NSMaxRange(image) { removeImage(image); return }
            // Al principio de la línea de debajo de una imagen: si hay texto, no se pega a la imagen; el cursor sube a ella.
            let ns = string as NSString
            if sel.location > 0, sel.location <= ns.length, ns.character(at: sel.location - 1) == 10, imageLine(at: sel.location - 1) != nil {
                let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
                let text = sel.location < ns.length ? ns.substring(with: line).trimmingCharacters(in: .newlines) : ""
                if !text.isEmpty { setSelectedRange(NSRange(location: sel.location - 1, length: 0)); return }
            }
        }
        if sel.length > 0, touchesMarks(sel) { eraseKeepingMarks(sel, caret: sel.location); return }
        if sel.length == 0 {
            // Con símbolos escondidos justo delante, se borra la letra que se ve, no el símbolo.
            var at = sel.location
            while markSpan(at: at - 1) != nil { at -= 1 }
            if at != sel.location {
                if at == 0 { return }
                if prefixZone(at: at).map({ at == NSMaxRange($0) }) != true {
                    // Una línea que empieza en negrita, justo debajo de un separador: tampoco se pega a él.
                    if removeDivider(at: at) { return }
                    let target = (string as NSString).rangeOfComposedCharacterSequence(at: at - 1)
                    eraseKeepingMarks(target, caret: target.location)
                    return
                }
                sel = NSRange(location: at, length: 0)
            } else if at > 0 {
                let target = (string as NSString).rangeOfComposedCharacterSequence(at: at - 1)
                if touchesMarks(target), prefixZone(at: at).map({ at == NSMaxRange($0) }) != true {
                    if removeDivider(at: at) { return }
                    eraseKeepingMarks(target, caret: target.location)
                    return
                }
            }
        }
        if sel.length == 0, let zone = prefixZone(at: sel.location), sel.location == NSMaxRange(zone) {
            if shouldChangeText(in: zone, replacementString: "") {
                textStorage?.replaceCharacters(in: zone, with: "")
                didChangeText()
            }
            return
        }
        if sel.length == 0, removeDivider(at: sel.location) { return }
        super.deleteBackward(sender)
    }

    // MARK: Pasar de un texto al de arriba o al de abajo

    /// El texto de la misma página que queda justo encima (o debajo) de este.
    private func neighbour(above: Bool) -> MarkdownTextView? {
        guard let window else { return nil }
        let mine = convert(bounds, to: nil)
        var best: MarkdownTextView?
        var bestGap = CGFloat.greatestFiniteMagnitude
        for other in Self.live.allObjects where other !== self && other.window === window && other.isEditable && !other.isHiddenOrHasHiddenAncestor {
            let theirs = other.convert(other.bounds, to: nil)
            // En la ventana, «arriba» es una y mayor.
            let gap: CGFloat = above ? theirs.minY - mine.maxY : mine.minY - theirs.maxY
            if gap > -2, gap < bestGap { bestGap = gap; best = other }
        }
        return best
    }

    /// Lleva el cursor al texto de arriba (a su final) o al de abajo (a su principio). Falso si no hay ninguno.
    @discardableResult
    private func focusNeighbour(above: Bool) -> Bool {
        guard let other = neighbour(above: above), let window else { return false }
        window.makeFirstResponder(other)
        let at = above ? (other.string as NSString).length : 0
        other.setSelectedRange(NSRange(location: at, length: 0))
        other.scrollRangeToVisible(other.selectedRange())
        return true
    }

    /// La altura del renglón donde está el cursor, para saber si es el primero o el último.
    private func caretRowY(_ location: Int) -> CGFloat? {
        guard let lm = layoutManager else { return nil }
        let ns = string as NSString
        if ns.length == 0 { return 0 }
        if location >= ns.length, ns.character(at: ns.length - 1) == 10 { return lm.extraLineFragmentRect.minY }
        let g = lm.glyphIndexForCharacter(at: min(location, ns.length - 1))
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY
    }

    override func moveUp(_ sender: Any?) {
        let before = selectedRange()
        let first: Bool = before.length == 0 && (caretRowY(before.location) ?? 1) <= (caretRowY(0) ?? 0) + 0.5
        if first, focusNeighbour(above: true) { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        let before = selectedRange()
        let end = (string as NSString).length
        let last: Bool = before.length == 0 && (caretRowY(before.location) ?? 0) >= (caretRowY(end) ?? 1) - 0.5
        if last, focusNeighbour(above: false) { return }
        super.moveDown(sender)
    }

    /// Un separador se borra entero, de un golpe: estando en él, o justo al principio de la línea de debajo.
    /// Sin esto, borrar lo devolvía a sus tres guiones y había que borrarlos uno a uno.
    private func removeDivider(at location: Int) -> Bool {
        let ns = string as NSString
        guard ns.length > 0 else { return false }
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        func isDivider(_ range: NSRange) -> Bool {
            let text = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 3 && (text.allSatisfy { $0 == "-" } || text.allSatisfy { $0 == "*" })
        }
        var target: NSRange?
        if isDivider(line) {
            target = line
        } else if location == line.location, line.location > 0 {
            // Al principio de la línea de debajo de un separador, borrar no se lo lleva: como en Notion, primero
            // se quita la línea vacía (si lo está) y el cursor sube al separador, que queda marcado. Borrar otra vez sí lo quita.
            let previous = ns.lineRange(for: NSRange(location: line.location - 1, length: 0))
            guard isDivider(previous) else { return false }
            let onDivider = line.location - 1
            let empty = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if empty {
                // Se quita la línea vacía: su salto de detrás, o el de delante si es la última.
                let gone = line.length > 0 ? line : NSRange(location: line.location - 1, length: 1)
                if shouldChangeText(in: gone, replacementString: "") {
                    textStorage?.replaceCharacters(in: gone, with: "")
                    didChangeText()
                }
            }
            let end = (string as NSString).length
            setSelectedRange(NSRange(location: min(onDivider, end), length: 0))
            return true
        }
        guard var range = target else { return false }
        // El último renglón no lleva salto detrás: se lleva el de delante, para no dejar una línea vacía.
        if NSMaxRange(range) == ns.length, !ns.substring(with: range).hasSuffix("\n"), range.location > 0 {
            range = NSRange(location: range.location - 1, length: range.length + 1)
        }
        guard shouldChangeText(in: range, replacementString: "") else { return true }
        textStorage?.replaceCharacters(in: range, with: "")
        didChangeText()
        setSelectedRange(NSRange(location: min(range.location, (string as NSString).length), length: 0))
        return true
    }

    // MARK: Barra de formato al seleccionar texto

    private func updateFormatBar() {
        let sel = selectedRange()
        guard focused, isEditable, sel.length > 0, let window, window.firstResponder === self else {
            if FormatBar.shared.owner === self { FormatBar.shared.hide() }
            return
        }
        FormatBar.shared.show(for: self, at: firstRect(forCharacterRange: sel, actualRange: nil))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, FormatBar.shared.owner === self { FormatBar.shared.hide() }
        if newWindow == nil { PagePicker.shared.hide(ifOwner: self) }
        if newWindow == nil, let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    // Los clics en el margen (el «+» y la flecha) se recogen aquí directamente: por el camino normal
    // no llegaban a esta vista, y por eso ni el «+» ni arrastrar la flecha hacían nada.
    private var clickMonitor: Any?

    /// Todos los trozos de texto vivos, para poder soltar una línea en otro trozo de la misma página.
    private static let live = NSHashTable<MarkdownTextView>.weakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.live.add(self); takePicked() } else { Self.live.remove(self) }
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard window != nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                  self.isEditable, !self.isHiddenOrHasHiddenAncestor else { return event }
            let p = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(p), self.visibleRect.contains(p), p.x >= 0, p.x < Self.gutter - 2,
                  let line = self.lineIndex(atPoint: p) else { return event }
            self.gutterClick(event, at: p, line: line)
            return nil
        }
    }

    private func gutterClick(_ event: NSEvent, at p: NSPoint, line: Int) {
        // En la flecha: ⇧ elige desde lo ya elegido (o desde el cursor) hasta esta línea; ⌘ la añade o la quita.
        if p.x >= Self.plusEdge, let onPick {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if flags == .shift || flags == .command {
                _ = window?.nextEvent(matching: [.leftMouseUp])
                Journal.log("Texto: " + (flags == .shift ? "⇧" : "⌘") + "+clic en la flecha de la línea \(line + 1) (elegir varias)")
                onPick(flags == .shift ? .extend(line) : .toggle(line))
                return
            }
            // Una línea ya elegida: su flecha lleva todo lo elegido (arrastrar) o abre el menú de todo ello (clic).
            if pickedLines.contains(line) {
                handleMouseDown(event, line: line, picked: true)
                return
            }
        }
        // Un clic normal en otra flecha o en el «+» deja de elegir.
        if !Self.picked.isEmpty { onPick?(.release) }
        // La flecha y el «+» van a la línea que se pulsa, y ahí se quedan.
        if window?.firstResponder !== self || !selectedLines.contains(line) {
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: min(lineStart(line), (string as NSString).length), length: 0))
        }
        if p.x < Self.plusEdge {
            // Pulsar aquí (el margen) y arrastrar dibuja un recuadro para elegir bloques, como en Notion. Sin arrastrar, el «+».
            if let onPick, PageSpace.dragStarts(event, keepClick: false) {
                Journal.log("Texto: arrastra desde el margen de la línea \(line + 1): recuadro para elegir")
                onPick(.box(event))
                return
            }
            addLineBelow(line)
        } else {
            handleMouseDown(event, line: line)
        }
    }

    /// Lo que hace cada botón de la barra.
    func applyFormat(_ kind: FormatBar.Kind) {
        switch kind {
        case .bold: wrap("**")
        case .italic: wrap("*")
        case .strike: wrap("~~")
        case .code: wrap("`")
        case .link: editLink()
        case .h1: setBlockPrefix("# ")
        case .h2: setBlockPrefix("## ")
        case .h3: setBlockPrefix("### ")
        case .text: setBlockPrefix("")
        case .list: setBlockPrefix("- ")
        case .task: setBlockPrefix("- [ ] ")
        case .quote: setBlockPrefix("> ")
        }
    }

    /// Convierte todas las líneas de la selección en título, lista, cita o texto.
    private func setBlockPrefix(_ prefix: String) {
        let ns = string as NSString
        let sel = selectedRange()
        let range = ns.lineRange(for: sel)
        var block = ns.substring(with: range)
        let endsWithNewline = block.hasSuffix("\n")
        if endsWithNewline { block.removeLast() }
        let changed = block.components(separatedBy: "\n").map { line -> String in
            let l = line as NSString
            let m = Self.blockPrefix.firstMatch(in: line, range: NSRange(location: 0, length: l.length))
            let indent = m.map { l.substring(with: $0.range(at: 1)) } ?? ""
            let rest = l.substring(from: m?.range.length ?? 0)
            return rest.trimmingCharacters(in: .whitespaces).isEmpty && prefix.isEmpty ? line : indent + prefix + rest
        }.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        guard shouldChangeText(in: range, replacementString: changed) else { return }
        textStorage?.replaceCharacters(in: range, with: changed)
        didChangeText()
        let length = (changed as NSString).length - (endsWithNewline ? 1 : 0)
        setSelectedRange(NSRange(location: range.location, length: length))
    }

    private func image(for path: String) -> (NSImage, URL)? {
        guard let url = resolveImage?(path) else { return nil }
        if let img = imageCache[url.path] { return (img, url) }
        guard url.isFileURL, let img = NSImage(contentsOf: url) else { return nil }
        imageCache[url.path] = img
        return (img, url)
    }

    // MARK: Tamaño

    /// Ancho del texto para un ancho de vista dado (se descuentan los márgenes).
    private func containerWidth(forViewWidth width: CGFloat) -> CGFloat {
        max(120, width - textContainerInset.width * 2)
    }

    func height(forWidth proposed: CGFloat) -> CGFloat {
        if compactWhenEmpty, !focused, string.isEmpty { return 10 }
        guard let lm = layoutManager, let tc = textContainer else { return 200 }
        // SwiftUI a veces pregunta con anchos diminutos para tantear: no se toman en serio,
        // o el texto se quedaría en una columna de una letra.
        let width = proposed >= 160 ? proposed : (bounds.width >= 160 ? bounds.width : Self.knownWidth)
        let doubled: CGFloat = width * 2
        let key = Int(doubled.rounded())
        if let known = measured[key] { return known }
        let target = containerWidth(forViewWidth: width)
        if abs(tc.size.width - target) > 0.5 {
            tc.size = NSSize(width: target, height: CGFloat.greatestFiniteMagnitude)
            // El ancho solo cambia el aspecto del texto si hay imágenes (se ajustan a él): sin ellas no hay nada que rehacer.
            if abs(lastWidth - width) > 40 { lastWidth = width; if !images.isEmpty { restyle() } }
        }
        let laying = CACurrentMediaTime()
        lm.ensureLayout(for: tc)
        TypingTiming.laidOut(CACurrentMediaTime() - laying)
        var used = lm.usedRect(for: tc).height + lm.extraLineFragmentRect.height
        // Una imagen se dibuja en el hueco que deja debajo de su línea. Si es la última línea del texto, ese hueco
        // no cuenta en la medida del texto y lo siguiente (un enlace, una tabla) se montaba encima de la imagen.
        if let last = images.max(by: { $0.range.location < $1.range.location }), NSMaxRange(last.range) >= (string as NSString).length {
            used += last.size.height + 16
        }
        // Si esto era solo un tanteo con otro ancho, al terminar se vuelve al ancho real de la vista;
        // si no, el texto se quedaba estrecho, en una columna.
        if bounds.width >= 160, abs(bounds.width - width) > 0.5 {
            DispatchQueue.main.async { [weak self] in self?.syncContainerToBounds() }
        }
        let height = max(30, ceil(used + textContainerInset.height * 2 + 4))
        measured[key] = height
        return height
    }

    private func syncContainerToBounds() {
        guard let tc = textContainer, bounds.width >= 160 else { return }
        let target = containerWidth(forViewWidth: bounds.width)
        if abs(tc.size.width - target) > 0.5 {
            tc.size = NSSize(width: target, height: CGFloat.greatestFiniteMagnitude)
            needsDisplay = true
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width >= 160 { Self.knownWidth = newSize.width }
        syncContainerToBounds()
    }

    /// El texto siempre ocupa el ancho real de la vista, aunque antes se haya medido con otro.
    override func layout() {
        super.layout()
        guard let tc = textContainer, bounds.width >= 160 else { return }
        let target = containerWidth(forViewWidth: bounds.width)
        if abs(tc.size.width - target) > 0.5 {
            tc.size = NSSize(width: target, height: CGFloat.greatestFiniteMagnitude)
            needsDisplay = true
        }
        // Las imágenes se ajustan al ancho de la página: si se midieron con otro ancho (al abrir la página
        // o al cambiar el tamaño de la ventana), se vuelven a calcular.
        // Mientras se arrastra el borde de la ventana no, para no recalcular en cada fotograma: al soltar.
        if !images.isEmpty, !inLiveResize, abs(max(200, target) - styledWidth) > 1 {
            restyle()
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? bounds.width : 680))
    }

    // MARK: Dibujo de imágenes

    private func imageRects() -> [(rect: NSRect, url: URL)] {
        guard let lm = layoutManager, let tc = textContainer else { return [] }
        return images.map { item in
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: item.range.location, length: max(1, min(item.range.length, 1))), actualCharacterRange: nil)
            let line = lm.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let origin = NSPoint(x: textContainerInset.width, y: line.maxY + textContainerInset.height + 6)
            _ = tc
            return (NSRect(origin: origin, size: item.size), item.url)
        }
    }

    private func charRect(_ r: NSRange) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer, r.length > 0, NSMaxRange(r) <= (string as NSString).length else { return nil }
        let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var box = lm.boundingRect(forGlyphRange: g, in: tc)
        box.origin.x += textContainerInset.width
        box.origin.y += textContainerInset.height
        return box
    }

    private func lineRect(forChars r: NSRange) -> NSRect? {
        guard let lm = layoutManager, r.location < (string as NSString).length else { return nil }
        let g = lm.glyphIndexForCharacter(at: r.location)
        var line = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
        line.origin.x += textContainerInset.width
        line.origin.y += textContainerInset.height
        return line
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        // Solo se decora lo que se pinta ahora (y un margen): recorrer todas las viñetas, casillas y citas de una página
        // larga en cada tecla era lo que más tardaba al escribir en ella.
        let shown: NSRange? = {
            guard let lm = layoutManager, let tc = textContainer else { return nil }
            let area = rect.offsetBy(dx: -textContainerInset.width, dy: -textContainerInset.height).insetBy(dx: 0, dy: -40)
            let glyphs = lm.glyphRange(forBoundingRect: area, in: tc)
            return lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }()
        func inView(_ r: NSRange) -> Bool {
            guard let shown else { return true }
            return r.location <= NSMaxRange(shown) && NSMaxRange(r) >= shown.location
        }
        // Asa ⋮⋮ de la línea bajo el ratón y línea de destino al arrastrar
        // Color de fondo de las líneas que lo llevan
        if let lm = layoutManager, let tc = textContainer {
            let length = (string as NSString).length
            for (r, name) in decor.tints where inView(r) && r.location < length && NSMaxRange(r) <= length {
                let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                let box = lm.boundingRect(forGlyphRange: g, in: tc)
                NSColor(SimpleTable.tint(name)).withAlphaComponent(0.2).setFill()
                NSBezierPath(roundedRect: NSRect(x: textContainerInset.width - 5, y: box.minY + textContainerInset.height,
                                                 width: bounds.width - textContainerInset.width * 2 + 10, height: max(box.height - 2, 8)),
                             xRadius: 4, yRadius: 4).fill()
            }
        }
        // Líneas elegidas como bloques (varias a la vez, como en Notion): un fondo verde suave de lado a lado,
        // centrado en la letra (sin el aire de debajo del párrafo) y del mismo ancho que el de los bloques.
        if !pickedLines.isEmpty, let lm = layoutManager {
            let length = (string as NSString).length
            Theme.greenNS.withAlphaComponent(0.16).setFill()
            var lastBottom = -CGFloat.infinity
            for i in pickedLines {
                let start = lineStart(i)
                var band: NSRect
                if start >= length {
                    band = lm.extraLineFragmentUsedRect
                    if band.height == 0 { continue }
                } else {
                    let end = i + 1 < cachedStarts.count ? cachedStarts[i + 1] - 1 : length
                    let last = min(max(start, end - 1), length - 1)
                    let top = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: start), effectiveRange: nil)
                    let bottom = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: last), effectiveRange: nil)
                    band = top.union(bottom)
                    if let image = imageRect(line: i) {
                        // De una imagen se ve la imagen (su línea no): el fondo la rodea a ella.
                        band = NSRect(x: band.minX, y: image.minY - textContainerInset.height, width: band.width, height: image.height)
                    } else if end < length,
                              let style = textStorage?.attribute(.paragraphStyle, at: last, effectiveRange: nil) as? NSParagraphStyle {
                        // Sin el interlineado de debajo (la última línea no lo lleva): todas las bandas igual de altas.
                        band.size.height = max(band.height - style.lineSpacing, 4)
                    }
                }
                var r = NSRect(x: textContainerInset.width - 6, y: band.minY + textContainerInset.height - 6,
                               width: bounds.width - textContainerInset.width * 2 + 12, height: band.height + 12)
                // Dos fondos seguidos nunca se pisan (se vería una raya más clara donde se juntan).
                if r.minY < lastBottom + 2 { r.size.height -= lastBottom + 2 - r.minY; r.origin.y = lastBottom + 2 }
                guard r.height > 2 else { continue }
                lastBottom = r.maxY
                guard r.intersects(rect) else { continue }
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
        }
        // Bloques de código: una caja, como en Notion
        if let lm = layoutManager, let tc = textContainer {
            let length = (string as NSString).length
            for r in decor.codeBlocks where inView(r) && r.length > 0 && NSMaxRange(r) <= length {
                let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                let box = lm.boundingRect(forGlyphRange: g, in: tc)
                let rect = NSRect(x: textContainerInset.width, y: box.minY + textContainerInset.height + 10,
                                  width: bounds.width - textContainerInset.width * 2, height: max(box.height - 10 - 14, 20))
                let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
                NSColor.labelColor.withAlphaComponent(0.055).setFill()
                path.fill()
                NSColor.labelColor.withAlphaComponent(0.09).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
        if isEditable, let h = markedLine, let r = handleRect(h) {
            drawHandle(r)
            drawPlus(NSRect(x: 4, y: r.minY, width: 18, height: r.height))
        }
        if let b = dropBoundary {
            let y: CGFloat
            if let r = rectForLine(b) { y = r.minY } else if let r = rectForLine(lines.count - 1) { y = r.maxY } else { y = 0 }
            Theme.greenNS.setFill()
            NSBezierPath(roundedRect: NSRect(x: Self.gutter, y: y - 1.5, width: bounds.width - Self.gutter - 4, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
        // Viñetas
        NSColor.labelColor.setFill()
        for r in decor.bullets where inView(r) {
            guard let b = charRect(r), let lm = layoutManager, let storage = textStorage, r.location < storage.length else { continue }
            let d: CGFloat = 5.5
            // El punto va a media altura de las letras de su renglón (medido desde la línea base), no a media altura
            // de la caja del renglón, que incluye el espacio entre líneas y lo dejaba caído.
            let glyph = lm.glyphIndexForCharacter(at: r.location)
            let fragment = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = fragment.minY + lm.location(forGlyphAt: glyph).y + textContainerInset.height
            let textAt = min(r.location + 2, storage.length - 1)
            let font = (storage.attribute(.font, at: textAt, effectiveRange: nil) as? NSFont) ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let middle = baseline - font.xHeight / 2
            NSBezierPath(ovalIn: NSRect(x: b.midX - d / 2, y: middle - d / 2, width: d, height: d)).fill()
        }
        // Casillas de tareas
        for (r, checked) in decor.boxes where inView(r) {
            guard let b = charRect(r) else { continue }
            let side: CGFloat = 15
            let box = NSRect(x: b.minX + 1, y: b.midY - side / 2, width: side, height: side)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            if checked {
                Theme.greenNS.setFill(); path.fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: box.minX + 3.5, y: box.midY))
                tick.line(to: NSPoint(x: box.minX + 6.5, y: box.maxY - 4))
                tick.line(to: NSPoint(x: box.maxX - 3.5, y: box.minY + 4))
                tick.lineWidth = 2; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
                NSColor.white.setStroke(); tick.stroke()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }
        // Citas: barra a la izquierda
        Theme.yellowNS.setFill()
        for r in decor.quotes where inView(r) {
            guard let l = lineRect(forChars: r) else { continue }
            NSBezierPath(rect: NSRect(x: textContainerInset.width, y: l.minY + 1, width: 3, height: l.height - 2)).fill()
        }
        // Separadores
        // El separador que tiene el cursor se marca en verde: es el que se borra con la tecla de borrar.
        var caretLine: Int?
        if window?.firstResponder === self, selectedRange().length == 0 {
            let whole = string as NSString
            caretLine = whole.lineRange(for: NSRange(location: min(selectedRange().location, whole.length), length: 0)).location
        }
        for r in decor.dividers where inView(r) {
            guard let l = lineRect(forChars: r) else { continue }
            let chosen: Bool = caretLine == r.location
            (chosen ? Theme.greenNS : NSColor.separatorColor).setFill()
            let thick: CGFloat = chosen ? 2 : 1
            NSBezierPath(rect: NSRect(x: textContainerInset.width, y: l.midY - (thick - 1) / 2, width: bounds.width - textContainerInset.width * 2, height: thick)).fill()
        }
        let caret = selectedRange()
        let chosenImage: NSRange? = window?.firstResponder === self && caret.length == 0 ? imageLine(at: caret.location) : nil
        for (index, (r, url)) in imageRects().enumerated() where r.intersects(rect.insetBy(dx: -4, dy: -4)) {
            // La imagen que tiene el cursor lleva un marco verde: es la que se borra con la tecla de borrar.
            if let chosenImage, index < images.count, images[index].range == chosenImage {
                Theme.greenNS.setStroke()
                let ring = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 10, yRadius: 10)
                ring.lineWidth = 2
                ring.stroke()
            }
            guard let img = imageCache[url.path] else { continue }
            defer {
                // Con el ratón encima, la imagen enseña una ✕ para quitarla.
                if isEditable, hoverImage == index {
                    let badge = closeBadge(r)
                    NSColor.black.withAlphaComponent(0.62).setFill()
                    NSBezierPath(ovalIn: badge).fill()
                    NSColor.white.setStroke()
                    let cross = NSBezierPath()
                    cross.move(to: NSPoint(x: badge.midX - 4, y: badge.midY - 4)); cross.line(to: NSPoint(x: badge.midX + 4, y: badge.midY + 4))
                    cross.move(to: NSPoint(x: badge.midX + 4, y: badge.midY - 4)); cross.line(to: NSPoint(x: badge.midX - 4, y: badge.midY + 4))
                    cross.lineWidth = 1.8
                    cross.lineCapStyle = .round
                    cross.stroke()
                }
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).addClip()
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
            NSColor.separatorColor.setStroke()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            border.lineWidth = 1
            border.stroke()
        }
    }

    // MARK: Asa ⋮⋮ para mover, borrar y convertir líneas (como en Notion)

    private var hoverLine: Int? {
        didSet { if hoverLine != oldValue { setNeedsDisplay(NSRect(x: 0, y: 0, width: Self.gutter, height: bounds.height)) } }
    }
    private var dropBoundary: Int? { didSet { if dropBoundary != oldValue { needsDisplay = true } } }

    /// La línea que lleva la flecha y el «+». Mientras se escribe en un texto, es la línea donde está el cursor
    /// y no se mueve con el ratón: así se ve dónde se ha hecho clic. Sin cursor en ningún texto, la del ratón.
    private var markedLine: Int? {
        if let editor = window?.firstResponder as? MarkdownTextView {
            guard editor === self else { return nil }
            return lineIndex(at: selectedRange().location)
        }
        return hoverLine
    }

    private func redrawGutter() { setNeedsDisplay(NSRect(x: 0, y: 0, width: Self.gutter, height: bounds.height)) }

    /// Las líneas que abarca lo seleccionado (una sola si solo hay cursor).
    private var selectedLines: ClosedRange<Int> {
        let sel = selectedRange()
        let first = lineIndex(at: sel.location)
        let last = sel.length > 0 ? lineIndex(at: max(sel.location, NSMaxRange(sel) - 1)) : first
        return first...max(first, last)
    }

    // Las líneas del texto y dónde empieza cada una se calculan una vez por cambio, no en cada movimiento del ratón.
    private var cachedLines: [String]?
    private var cachedStarts: [Int] = []
    private var cachedLength = -1

    private func refreshLineCache() {
        let length = textStorage?.length ?? 0
        guard length != cachedLength || cachedStarts.isEmpty else { return }
        cachedLength = length
        // Solo dónde empieza cada línea (se usa al pintar, en cada tecla); el texto de cada línea, cuando se pide.
        cachedLines = nil
        let ns = string as NSString
        var chars = [unichar](repeating: 0, count: ns.length)
        ns.getCharacters(&chars, range: NSRange(location: 0, length: ns.length))
        var starts = [0]
        starts.reserveCapacity(cachedStarts.count + 8)
        for (i, c) in chars.enumerated() where c == 10 { starts.append(i + 1) }
        cachedStarts = starts
    }

    override func didChangeText() {
        cachedLength = -1
        measured.removeAll()
        super.didChangeText()
        if PagePicker.shared.owner === self { DispatchQueue.main.async { [weak self] in if let self { PagePicker.shared.follow(self) } } }
    }

    private var lines: [String] {
        refreshLineCache()
        if let cachedLines { return cachedLines }
        let all = string.components(separatedBy: "\n")
        cachedLines = all
        return all
    }

    private func lineStart(_ index: Int) -> Int {
        refreshLineCache()
        return index >= 0 && index < cachedStarts.count ? cachedStarts[index] : (textStorage?.length ?? 0)
    }

    private func lineIndex(at charIndex: Int) -> Int {
        refreshLineCache()
        var lo = 0, hi = max(0, cachedStarts.count - 1)
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cachedStarts[mid] <= charIndex { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Rectángulo (en coordenadas de la vista) de la primera línea visual de una línea del texto.
    private func rectForLine(_ index: Int) -> NSRect? {
        guard let lm = layoutManager, index >= 0, index < lines.count else { return nil }
        let start = lineStart(index)
        if start >= (string as NSString).length {
            var r = lm.extraLineFragmentRect
            if r.height == 0 { return nil }
            r.origin.x += textContainerInset.width; r.origin.y += textContainerInset.height
            return r
        }
        let g = lm.glyphIndexForCharacter(at: start)
        var r = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        r.origin.x += textContainerInset.width; r.origin.y += textContainerInset.height
        return r
    }

    /// La línea del texto que hay a la altura del puntero (se busca por altura, no por la letra que haya debajo).
    private func lineIndex(atPoint p: NSPoint) -> Int? {
        let count = lines.count
        guard count > 0 else { return nil }
        var lo = 0, hi = count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if let r = rectForLine(mid), r.minY <= p.y { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func handleRect(_ index: Int) -> NSRect? {
        guard let r = rectForLine(index) else { return nil }
        // En una imagen, el asa va junto a su esquina de arriba, no en su línea de texto (que no se ve).
        if let rect = imageRect(line: index) { return NSRect(x: Self.plusEdge + 1, y: rect.minY + 4, width: 18, height: 22) }
        var mid = r.minY + min(r.height, 30) / 2
        // Se centra en la letra de la primera línea, no en la caja del párrafo (que incluye el espacio de arriba).
        let start = lineStart(index)
        if let lm = layoutManager, let storage = textStorage, start < storage.length {
            let g = lm.glyphIndexForCharacter(at: start)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            // La letra de referencia es la primera visible (el símbolo escondido del principio es diminuto).
            let visible = min(prefixZone(at: start).map { NSMaxRange($0) } ?? start, storage.length - 1)
            let font = (storage.attribute(.font, at: max(start, visible), effectiveRange: nil) as? NSFont) ?? MarkdownStyler.bodyFont
            let baseline = frag.minY + lm.location(forGlyphAt: g).y + textContainerInset.height
            mid = baseline - font.capHeight / 2
            // En una línea vacía no hay letra con la que cuadrar: se centra con el cursor.
            if index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                mid = r.minY + max(8, (r.height - MarkdownStyler.paragraph.paragraphSpacing) / 2)
            }
        }
        return NSRect(x: Self.plusEdge + 1, y: mid - 11, width: 18, height: 22)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self && (t.userInfo?["asa"] as? Bool) == true { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["asa": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        hoverLine = lineIndex(atPoint: p)
        hoverImage = imageRects().firstIndex { $0.rect.contains(p) }
        if p.x < Self.gutter { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if dropBoundary == nil { hoverLine = nil }
        hoverImage = nil
    }

    /// El indicador de la línea: una flechita que apunta al párrafo. Clic: menú. Arrastrar: mover.
    private func drawHandle(_ r: NSRect) {
        Theme.greenNS.withAlphaComponent(0.85).setFill()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.midX - 3.5, y: r.midY - 5.5))
        path.line(to: NSPoint(x: r.midX + 4.5, y: r.midY))
        path.line(to: NSPoint(x: r.midX - 3.5, y: r.midY + 5.5))
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 2
        Theme.greenNS.withAlphaComponent(0.85).setStroke()
        path.stroke()
        path.fill()
    }

    private func drawPlus(_ r: NSRect) {
        NSColor.tertiaryLabelColor.setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: r.midX - 5, y: r.midY)); path.line(to: NSPoint(x: r.midX + 5, y: r.midY))
        path.move(to: NSPoint(x: r.midX, y: r.midY - 5)); path.line(to: NSPoint(x: r.midX, y: r.midY + 5))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.stroke()
    }

    private var slashPicked = false

    /// El «+» de una línea: abre una línea vacía justo debajo y deja el cursor en ella.
    /// Ahí se escribe sin más, o se pulsa «/» para elegir qué poner.
    private func addLineBelow(_ line: Int) {
        window?.makeFirstResponder(self)
        var ls = lines
        guard ls.indices.contains(line) else { return }
        // Si la línea ya está vacía, se usa esa misma.
        let target = ls[line].trimmingCharacters(in: .whitespaces).isEmpty ? line : line + 1
        if target != line { ls.insert("", at: target) }
        replaceAll(ls, caretLine: target)
        setSelectedRange(NSRange(location: lineStart(target), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// Clic en el asa: menú. Arrastrar el asa: mover la línea.
    private func handleMouseDown(_ event: NSEvent, line: Int, click: (() -> Void)? = nil, picked: Bool = false) {
        let start = convert(event.locationInWindow, from: nil)
        var dragging = false
        var target: MarkdownTextView?
        // Un pulso periódico mantiene el arrastre vivo aunque el ratón esté quieto: así la página sigue
        // deslizándose cuando llevas la línea al borde, en vez de quedarse parada hasta que mueves el ratón.
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.016)
        defer { NSEvent.stopPeriodicEvents() }
        while let ev = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            let inWindow = ev.type == .periodic ? (window?.mouseLocationOutsideOfEventStream ?? .zero) : ev.locationInWindow
            if ev.type == .periodic {
                guard dragging, edgeScroll(mouseInWindow: inWindow) else { continue }
            }
            let p = convert(inWindow, from: nil)
            if ev.type == .leftMouseUp { break }
            if !dragging && hypot(p.x - start.x, p.y - start.y) > 3 { dragging = true; NSCursor.closedHand.set() }
            if dragging {
                // El destino puede ser este texto u otro de la misma página (al otro lado de una tabla, de un código…).
                let hit = dropTarget(windowPoint: inWindow)
                if target !== hit?.view { target?.dropBoundary = nil }
                target = hit?.view
                if let hit, hit.view.dropBoundary != hit.boundary { hit.view.dropBoundary = hit.boundary }
            }
        }
        NSCursor.arrow.set()
        let boundary = target?.dropBoundary
        target?.dropBoundary = nil
        dropBoundary = nil
        guard dragging else {
            if picked { onPick?(.menu); return }
            if let click { click() } else { showLineMenu(line, at: start) }
            return
        }
        if picked {
            // Lo elegido va junto adonde se suelte (dentro de este texto o de otro de la página).
            guard let target, let boundary, let key = target.segmentKey else {
                Journal.log("Texto: arrastra lo elegido y lo suelta sin destino válido")
                return
            }
            onPick?(.moveTo(key, boundary))
            return
        }
        guard let target, let boundary, lines.indices.contains(line) else {
            Journal.log("Texto: arrastra la línea \(line + 1) y la suelta sin destino válido")
            return
        }
        Journal.log("Texto: arrastra la línea \(line + 1) " + (target === self ? "al hueco \(boundary) de su mismo bloque" : "a otro bloque de texto (hueco \(boundary))"))
        if target === self {
            moveLine(line, toBoundary: boundary)
        } else {
            // A otro trozo: primero se pone allí y luego se quita de aquí.
            let text = lines[line]
            target.insertLine(text, atBoundary: boundary)
            var rest = lines
            rest.remove(at: line)
            if rest.isEmpty { rest = [""] }
            replaceAll(rest, caretLine: max(0, min(line, rest.count - 1)))
            target.window?.makeFirstResponder(target)
        }
    }

    /// El trozo de texto de esta página más cercano al puntero, y entre qué líneas caería lo que se suelte.
    private func dropTarget(windowPoint: NSPoint) -> (view: MarkdownTextView, boundary: Int)? {
        var best: (view: MarkdownTextView, boundary: Int, distance: CGFloat)?
        for view in Self.live.allObjects where view.window === window && view.enclosingScrollView === enclosingScrollView
            && view.isEditable && !view.isHiddenOrHasHiddenAncestor {
            let p = view.convert(windowPoint, from: nil)
            let distance: CGFloat
            let boundary: Int
            if p.y < 0 {
                distance = -p.y; boundary = 0
            } else if p.y > view.bounds.height {
                distance = p.y - view.bounds.height; boundary = view.lines.count
            } else {
                distance = 0
                if let i = view.lineIndex(atPoint: p), let r = view.rectForLine(i) { boundary = p.y > r.midY ? i + 1 : i } else { boundary = view.lines.count }
            }
            if best == nil || distance < best!.distance { best = (view, boundary, distance) }
        }
        return best.map { ($0.view, $0.boundary) }
    }

    var segmentKey: UUID?

    /// Un bloque (una tabla, un cubo…) que se arrastra por encima de un texto: marca con la raya verde entre qué
    /// dos líneas caería y dice en qué texto y en qué punto. Nada si el puntero no está sobre un texto de la página.
    static func blockDrop(windowPoint: NSPoint, in window: NSWindow) -> (key: UUID, location: Int)? {
        var found: (view: MarkdownTextView, boundary: Int)?
        for view in live.allObjects where view.window === window && view.isEditable && view.segmentKey != nil && !view.isHiddenOrHasHiddenAncestor {
            let p = view.convert(windowPoint, from: nil)
            guard p.y >= 0, p.y <= view.bounds.height, p.x >= 0, p.x <= view.bounds.width, view.visibleRect.contains(p) else { continue }
            var boundary = view.lines.count
            if let i = view.lineIndex(atPoint: p), let r = view.rectForLine(i) { boundary = p.y > r.midY ? i + 1 : i }
            found = (view, boundary)
            break
        }
        for view in live.allObjects where view !== found?.view && view.dropBoundary != nil { view.dropBoundary = nil }
        guard let found, let key = found.view.segmentKey else { return nil }
        if found.view.dropBoundary != found.boundary { found.view.dropBoundary = found.boundary }
        return (key, found.view.lineStart(found.boundary))
    }

    static func clearBlockDrop() {
        for view in live.allObjects where view.dropBoundary != nil { view.dropBoundary = nil }
    }

    /// Recibe una línea arrastrada desde otro trozo de texto.
    private func insertLine(_ text: String, atBoundary boundary: Int) {
        var ls = lines
        // Un trozo vacío (solo una línea en blanco) se queda con la línea, sin dejar el hueco.
        if ls.count == 1, ls[0].trimmingCharacters(in: .whitespaces).isEmpty {
            ls = [text]
            replaceAll(ls, caretLine: 0)
            return
        }
        let at = max(0, min(boundary, ls.count))
        ls.insert(text, at: at)
        replaceAll(ls, caretLine: at)
    }

    /// Desliza la página cuando el puntero se acerca al borde de arriba o de abajo de lo visible, más rápido
    /// cuanto más cerca. Devuelve si se ha movido algo. (El deslizamiento automático de AppKit solo actúa al
    /// salir de la ventana, y con la ventana pegada al borde de la pantalla eso no se puede.)
    private func edgeScroll(mouseInWindow: NSPoint) -> Bool {
        guard let scroll = enclosingScrollView else { return false }
        return PageSpace(scroll: scroll).edgeScroll(mouseInWindow: mouseInWindow)
    }

    private func replaceAll(_ newLines: [String], caretLine: Int) {
        let text = newLines.joined(separator: "\n")
        let full = NSRange(location: 0, length: (string as NSString).length)
        guard shouldChangeText(in: full, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: full, with: text)
        didChangeText()
        let loc = min(lineStart(caretLine), (string as NSString).length)
        setSelectedRange(NSRange(location: loc, length: 0))
    }

    func moveLine(_ from: Int, toBoundary boundary: Int) {
        var ls = lines
        guard ls.indices.contains(from) else { return }
        let dest = boundary > from ? boundary - 1 : boundary
        guard dest != from, dest >= 0, dest <= ls.count - 1 || boundary == ls.count else { return }
        let item = ls.remove(at: from)
        ls.insert(item, at: min(dest, ls.count))
        replaceAll(ls, caretLine: min(dest, ls.count - 1))
    }

    private var menuLine = 0

    private func showLineMenu(_ line: Int, at p: NSPoint) {
        menuLine = line
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ sel: Selector, tag: Int = 0, to m: NSMenu) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self; it.tag = tag
            it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            m.addItem(it)
        }
        add("Eliminar", "trash", #selector(lineDelete(_:)), to: menu)
        add("Duplicar", "plus.square.on.square", #selector(lineDuplicate(_:)), to: menu)
        add("Subir", "arrow.up", #selector(lineUp(_:)), to: menu)
        add("Bajar", "arrow.down", #selector(lineDown(_:)), to: menu)
        menu.addItem(.separator())
        let turn = NSMenuItem(title: "Convertir en", action: nil, keyEquivalent: "")
        turn.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        let sub = NSMenu()
        for (i, b) in Self.turnInto.enumerated() { add(b.0, b.1, #selector(lineTurn(_:)), tag: i, to: sub) }
        turn.submenu = sub
        menu.addItem(turn)
        let color = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        color.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        let colors = NSMenu()
        add("Sin color", "circle.slash", #selector(lineColor(_:)), tag: -1, to: colors)
        for (i, c) in SimpleTable.palette.enumerated() { add(c.1, "circle.fill", #selector(lineColor(_:)), tag: i, to: colors) }
        color.submenu = colors
        menu.addItem(color)
        menu.popUp(positioning: nil, at: NSPoint(x: p.x, y: p.y + 6), in: self)
    }

    static let turnInto: [(String, String, String)] = [
        ("Texto", "text.alignleft", ""), ("Título grande", "textformat.size.larger", "# "),
        ("Título mediano", "textformat.size", "## "), ("Título pequeño", "textformat.size.smaller", "### "),
        ("Lista", "list.bullet", "- "), ("Lista numerada", "list.number", "1. "),
        ("Tareas", "checklist", "- [ ] "), ("Cita", "text.quote", "> "),
    ]
    private static let blockPrefix = try! NSRegularExpression(pattern: #"^(\s*)(#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+\. |> )?"#)

    @objc private func lineDelete(_ s: Any?) {
        var ls = lines
        guard ls.indices.contains(menuLine) else { return }
        ls.remove(at: menuLine)
        if ls.isEmpty { ls = [""] }
        replaceAll(ls, caretLine: max(0, min(menuLine, ls.count - 1)))
    }
    @objc private func lineDuplicate(_ s: Any?) {
        var ls = lines
        guard ls.indices.contains(menuLine) else { return }
        ls.insert(ls[menuLine], at: menuLine + 1)
        replaceAll(ls, caretLine: menuLine + 1)
    }
    @objc private func lineColor(_ s: NSMenuItem) {
        var ls = lines
        guard ls.indices.contains(menuLine) else { return }
        ls[menuLine] = Self.colored(ls[menuLine], s.tag >= 0 && s.tag < SimpleTable.palette.count ? SimpleTable.palette[s.tag].0 : nil)
        replaceAll(ls, caretLine: min(menuLine + 1, ls.count - 1))
    }

    /// La línea con ese color de fondo (sin color: se le quita).
    static func colored(_ line: String, _ color: String?) -> String {
        var l = line
        let ns = l as NSString
        if let m = MarkdownStyler.tint.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) { l = ns.substring(to: m.range.location) }
        if let color { l += " {\(color)}" }
        return l
    }

    /// La línea convertida en otro tipo («# », «- [ ] »…), con su sangría y su texto.
    static func turned(_ line: String, into prefix: String) -> String {
        let l = line as NSString
        let m = blockPrefix.firstMatch(in: line, range: NSRange(location: 0, length: l.length))
        let indent = m.map { l.substring(with: $0.range(at: 1)) } ?? ""
        let rest = l.substring(from: m?.range.length ?? 0)
        return indent + prefix + rest
    }
    @objc private func lineUp(_ s: Any?) { if menuLine > 0 { moveLine(menuLine, toBoundary: menuLine - 1) } }
    @objc private func lineDown(_ s: Any?) { if menuLine < lines.count - 1 { moveLine(menuLine, toBoundary: menuLine + 2) } }
    @objc private func lineTurn(_ s: NSMenuItem) {
        var ls = lines
        guard ls.indices.contains(menuLine) else { return }
        ls[menuLine] = Self.turned(ls[menuLine], into: Self.turnInto[s.tag].2)
        replaceAll(ls, caretLine: menuLine)
    }

    // ⌘⇧↑ / ⌘⇧↓ (o ⌥⇧↑ / ⌥⇧↓) mueven la línea actual
    override func keyDown(with event: NSEvent) {
        // Con el menú «@» abierto, ↑↓, Intro, Tab y Esc son para él.
        if PagePicker.shared.handleKey(event, in: self) { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Esc escribiendo: las líneas donde está el cursor quedan elegidas como bloques (como en Notion). Desde ahí,
        // ⇧↑ / ⇧↓ eligen más, Borrar las quita, ⌘C / ⌘X / ⌘D copian, cortan o duplican, y Esc lo suelta.
        if event.keyCode == 53, flags.intersection([.command, .shift, .option, .control]).isEmpty, isEditable,
           let onPick, segmentKey != nil, !hasMarkedText() {
            let range = selectedLines
            Journal.log("Texto: Esc elige como bloques las líneas \(range.lowerBound + 1)–\(range.upperBound + 1)")
            window?.makeFirstResponder(nil)
            onPick(.lines(range))
            return
        }
        if (flags == [.command, .shift] || flags == [.option, .shift]) && (event.keyCode == 126 || event.keyCode == 125) {
            let line = lineIndex(at: selectedRange().location)
            if event.keyCode == 126, line > 0 { moveLine(line, toBoundary: line - 1) }
            if event.keyCode == 125, line < lines.count - 1 { moveLine(line, toBoundary: line + 2) }
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Scroll: el editor no se desplaza solo, lo hace la página
    override func scrollWheel(with event: NSEvent) {
        if FormatBar.shared.owner === self { FormatBar.shared.hide() }
        PagePicker.shared.hide(ifOwner: self)
        if let sv = enclosingScrollView { sv.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    // MARK: Ratón: casillas e imágenes

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isEditable, p.x < Self.gutter - 2, let line = lineIndex(atPoint: p) {
            gutterClick(event, at: p, line: line)
            return
        }
        for (index, item) in imageRects().enumerated() where item.rect.contains(p) {
            let url = item.url
            // Una imagen se coge y se arrastra a otro sitio de la página, igual que una línea por su asa.
            // Un clic la elige (marco verde: ya se puede borrar con la tecla); dos clics la abren.
            if isEditable, index < images.count {
                let range = images[index].range
                // La ✕ de la esquina la quita sin más.
                if closeBadge(item.rect).insetBy(dx: -3, dy: -3).contains(p) { removeImage(range); hoverImage = nil; return }
                let twice = event.clickCount >= 2
                handleMouseDown(event, line: lineIndex(at: range.location), click: { [weak self] in
                    guard let self else { return }
                    self.window?.makeFirstResponder(self)
                    self.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
                    self.needsDisplay = true
                    if twice { NSWorkspace.shared.open(url) }
                })
            } else {
                NSWorkspace.shared.open(url)
            }
            return
        }
        if let lm = layoutManager, let tc = textContainer {
            let local = NSPoint(x: p.x - textContainerInset.width, y: p.y - textContainerInset.height)
            let idx = lm.characterIndex(for: local, in: tc, fractionOfDistanceBetweenInsertionPoints: nil)
            for box in checkboxes where NSLocationInRange(idx, NSRange(location: box.range.location, length: box.range.length + 1)) {
                let replacement = box.checked ? "[ ]" : "[x]"
                if shouldChangeText(in: box.range, replacementString: replacement) {
                    textStorage?.replaceCharacters(in: box.range, with: replacement)
                    didChangeText()
                }
                return
            }
        }
        // Seleccionando texto con el ratón: si sale de este texto hacia otro bloque, se pasa a elegir bloques enteros.
        let plain = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        pressLine = onPick != nil && isEditable && event.clickCount == 1 && plain ? lineIndex(atPoint: p) : nil
        super.mouseDown(with: event)
        let from = sweepAway ? pressLine : nil
        pressLine = nil
        sweepAway = false
        if let from {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            Journal.log("Texto: seleccionando desde la línea \(from + 1) sale del texto: pasa a elegir bloques")
            onPick?(.sweep(from))
            return
        }
        stepOffDivider(clickY: p.y)
    }

    /// La línea donde se pulsó, mientras se selecciona texto con el ratón.
    private var pressLine: Int?
    /// La selección de texto se ha dado por terminada para seguir eligiendo bloques.
    private var sweepAway = false
    /// Hacia dónde hay más página: hacia arriba no la hay en el primer texto; hacia abajo, en el último.
    var sweepUp = false
    var sweepDown = false

    override func autoscroll(with event: NSEvent) -> Bool {
        checkSweep(event)
        if sweepAway { return false }
        return super.autoscroll(with: event)
    }

    /// Seleccionando texto, ¿ha salido el ratón de este texto, por arriba o por abajo, hacia otra parte de la página?
    /// Entonces la selección de texto se termina aquí (como si se soltara) y, al volver de ella, se eligen bloques.
    private func checkSweep(_ event: NSEvent?) {
        guard pressLine != nil, !sweepAway, let window else { return }
        let inWindow = event.flatMap { $0.window === window && $0.type == .leftMouseDragged ? $0.locationInWindow : nil }
            ?? window.mouseLocationOutsideOfEventStream
        let p = convert(inWindow, from: nil)
        guard (sweepUp && p.y < -12) || (sweepDown && p.y > bounds.height + 12) else { return }
        sweepAway = true
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
            NSApp.postEvent(up, atStart: true)
        }
    }

    /// Un clic nunca deja el cursor en un separador: por debajo de la raya va a la línea de debajo (si no la hay,
    /// se abre una); por encima, al final de la línea de arriba. Así se escribe donde se ha pulsado.
    private func stepOffDivider(clickY: CGFloat) {
        guard isEditable, selectedRange().length == 0 else { return }
        let (range, line) = currentLine()
        guard line.count >= 3, line.allSatisfy({ $0 == "-" }), let rect = lineRect(forChars: range) else { return }
        let ns = string as NSString
        let lineEnd = range.location + (line as NSString).length
        if clickY >= rect.midY || range.location == 0 {
            if NSMaxRange(range) > lineEnd {
                setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            } else {
                let end = NSRange(location: ns.length, length: 0)
                guard shouldChangeText(in: end, replacementString: "\n") else { return }
                textStorage?.replaceCharacters(in: end, with: "\n")
                didChangeText()
                setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
            }
        } else {
            setSelectedRange(NSRange(location: range.location - 1, length: 0))
        }
    }

    /// Un enlace del texto se abre al lado, como los de «Enlaces web» (con ⌘ pulsado, en el navegador).
    override func clicked(onLink link: Any, at charIndex: Int) {
        // Un enlace a otra página del cuaderno («[Título](id.md)»): se abre esa página.
        if let page = PageRef.id(fromLink: link) { PageLinks.shared.open(page); return }
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { LinkStore.openWeb(url) }
        else { super.clicked(onLink: link, at: charIndex) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for (r, _) in imageRects() { addCursorRect(r, cursor: isEditable ? .openHand : .pointingHand) }
    }

    // Botón derecho sobre una imagen: abrirla o quitarla.
    private var menuImage: (range: NSRange, url: URL)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        for (index, item) in imageRects().enumerated() where item.rect.contains(p) && index < images.count {
            menuImage = (images[index].range, item.url)
            let menu = NSMenu()
            menu.addItem(withTitle: "Abrir la imagen", action: #selector(openMenuImage), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Enseñar en el Finder", action: #selector(revealMenuImage), keyEquivalent: "").target = self
            if isEditable {
                menu.addItem(.separator())
                menu.addItem(withTitle: "Quitar la imagen", action: #selector(removeMenuImage), keyEquivalent: "").target = self
            }
            return menu
        }
        let menu = super.menu(for: event)
        // Con texto seleccionado, «Eliminar» lo quita (como Borrar), arriba del todo.
        if let menu, isEditable, selectedRange().length > 0 {
            let item = NSMenuItem(title: "Eliminar", action: #selector(deleteSelectedFromMenu), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        return menu
    }

    @objc private func deleteSelectedFromMenu() {
        Journal.log("Texto: elimina lo seleccionado desde el botón derecho")
        delete(nil)
    }

    @objc private func openMenuImage() { if let url = menuImage?.url { NSWorkspace.shared.open(url) } }
    @objc private func revealMenuImage() { if let url = menuImage?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    @objc private func removeMenuImage() {
        // La línea se busca otra vez: el texto puede haber cambiado desde que se abrió el menú.
        guard let wanted = menuImage, let now = images.first(where: { $0.range == wanted.range && $0.url == wanted.url }) else { return }
        removeImage(now.range)
    }

    // MARK: Teclado: listas que continúan solas

    private func currentLine() -> (range: NSRange, text: String) {
        let ns = string as NSString
        let r = ns.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        var t = ns.substring(with: r)
        if t.hasSuffix("\n") { t.removeLast() }
        return (r, t)
    }

    private static let listPrefix = try! NSRegularExpression(pattern: #"^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)\. |> )"#)

    override func insertNewline(_ sender: Any?) {
        let (range, line) = currentLine()
        let ns = line as NSString
        guard selectedRange().length == 0,
              let m = Self.listPrefix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            super.insertNewline(sender); return
        }
        let prefix = ns.substring(with: m.range)
        let rest = ns.substring(from: m.range.length).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty {
            // Línea de lista vacía: se sale de la lista.
            let r = NSRange(location: range.location, length: m.range.length)
            if shouldChangeText(in: r, replacementString: "") { textStorage?.replaceCharacters(in: r, with: ""); didChangeText() }
            return
        }
        var next = prefix
        if m.range(at: 3).location != NSNotFound, let n = Int(ns.substring(with: m.range(at: 3))) {
            next = ns.substring(with: m.range(at: 1)) + "\(n + 1). "
        } else if prefix.contains("[x]") || prefix.contains("[X]") {
            next = prefix.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        }
        insertText("\n" + next, replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        let (range, line) = currentLine()
        if Self.listPrefix.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
            let r = NSRange(location: range.location, length: 0)
            if shouldChangeText(in: r, replacementString: "  ") { textStorage?.replaceCharacters(in: r, with: "  "); didChangeText() }
            return
        }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        let (range, line) = currentLine()
        let spaces = line.prefix(while: { $0 == " " }).count
        guard spaces > 0 else { return }
        let r = NSRange(location: range.location, length: min(2, spaces))
        if shouldChangeText(in: r, replacementString: "") { textStorage?.replaceCharacters(in: r, with: ""); didChangeText() }
    }

    // Negrita y cursiva con ⌘B / ⌘I: envuelven la selección en Markdown.
    private func wrap(_ marker: String) {
        var sel = selectedRange()
        let ns = string as NSString
        // Si la selección empieza en el símbolo escondido de un título o una lista, ese símbolo se queda fuera.
        if sel.length > 0, let zone = prefixZone(at: sel.location), sel.location < NSMaxRange(zone), NSMaxRange(zone) <= NSMaxRange(sel) {
            sel = NSRange(location: NSMaxRange(zone), length: NSMaxRange(sel) - NSMaxRange(zone))
            setSelectedRange(sel)
        }
        let ml = (marker as NSString).length
        let inner = ns.substring(with: sel)
        func put(_ text: String, in range: NSRange, select: NSRange) {
            guard shouldChangeText(in: range, replacementString: text) else { return }
            textStorage?.replaceCharacters(in: range, with: text)
            didChangeText()
            setSelectedRange(select)
        }
        // Ya lo tiene alrededor: se le quita.
        if sel.length > 0, sel.location >= ml, NSMaxRange(sel) + ml <= ns.length,
           ns.substring(with: NSRange(location: sel.location - ml, length: ml)) == marker,
           ns.substring(with: NSRange(location: NSMaxRange(sel), length: ml)) == marker {
            let doubled = marker == "*" && ((sel.location > ml && ns.substring(with: NSRange(location: sel.location - 2, length: 1)) == "*")
                                            && !(sel.location > 2 && ns.substring(with: NSRange(location: sel.location - 3, length: 1)) == "*"))
            if !doubled {
                put(inner, in: NSRange(location: sel.location - ml, length: sel.length + ml * 2), select: NSRange(location: sel.location - ml, length: sel.length))
                return
            }
        }
        // …o lo lleva dentro de la selección.
        if sel.length > ml * 2, inner.hasPrefix(marker), inner.hasSuffix(marker), !(marker == "*" && inner.hasPrefix("**") && !inner.hasPrefix("***")) {
            let core = (inner as NSString).substring(with: NSRange(location: ml, length: sel.length - ml * 2))
            put(core, in: sel, select: NSRange(location: sel.location, length: (core as NSString).length))
            return
        }
        if inner.contains("\n") {
            // Varias líneas: cada una lleva su formato.
            let text = inner.components(separatedBy: "\n").map { line -> String in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? line : line.replacingOccurrences(of: t, with: marker + t + marker)
            }.joined(separator: "\n")
            put(text, in: sel, select: NSRange(location: sel.location, length: (text as NSString).length))
            return
        }
        // Lo que ya llevara ese mismo formato por dentro se limpia, para no dejar símbolos sueltos.
        let core = inner.isEmpty ? "texto" : (marker == "*" ? inner : inner.replacingOccurrences(of: marker, with: ""))
        put(marker + core + marker, in: sel, select: NSRange(location: sel.location + ml, length: (core as NSString).length))
    }

    /// ⌘K o el botón «Enlace»: como la dirección no se ve en el texto, se pone, se cambia o se quita desde una ventanita.
    private func editLink() {
        guard let window else { return }
        let ns = string as NSString
        let sel = selectedRange()
        let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        let existing = MarkdownStyler.link.matches(in: string, range: lineRange)
            .first { sel.location <= NSMaxRange($0.range) && NSMaxRange(sel) >= $0.range.location }
        if existing == nil, sel.length == 0 || ns.substring(with: sel).contains("\n") { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Poner un enlace" : "Cambiar el enlace"
        alert.informativeText = existing == nil ? "Pega o escribe la dirección." : "Deja la dirección vacía para quitar el enlace: el texto se queda."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://…"
        field.stringValue = existing.map { ns.substring(with: $0.range(at: 2)) } ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Guardar")
        alert.addButton(withTitle: "Cancelar")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn else { return }
            let address = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "%20")
            let now = self.string as NSString
            let range: NSRange, text: String, caret: Int
            if let m = existing {
                guard NSMaxRange(m.range) <= now.length else { return }
                let label = now.substring(with: m.range(at: 1))
                range = m.range
                text = address.isEmpty ? label : "[\(label)](\(address))"
                caret = m.range.location + (address.isEmpty ? 0 : 1) + (label as NSString).length
            } else {
                guard !address.isEmpty, NSMaxRange(sel) <= now.length else { return }
                let label = now.substring(with: sel)
                range = sel
                text = "[\(label)](\(address))"
                caret = sel.location + 1 + (label as NSString).length
            }
            guard self.shouldChangeText(in: range, replacementString: text) else { return }
            self.textStorage?.replaceCharacters(in: range, with: text)
            self.didChangeText()
            self.restyle()
            self.setSelectedRange(NSRange(location: caret, length: 0))
            self.window?.makeFirstResponder(self)
        }
    }

    /// Atajos de formato, con las mismas teclas que Notion.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard window?.firstResponder === self, flags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            switch key {
            case "b": wrap("**"); return true
            case "i": wrap("*"); return true
            case "e": wrap("`"); return true
            case "k": editLink(); return true
            case "\r": toggleCheckbox(); return true
            default: break
            }
        } else if flags == [.command, .shift] {
            if key == "s" { wrap("~~"); return true }
        } else if flags == [.command, .option] {
            // ⌥ cambia la letra que llega; la tecla física no engaña.
            let prefixes: [UInt16: String] = [29: "", 18: "# ", 19: "## ", 20: "### ", 21: "- [ ] ", 23: "- ", 22: "1. "]
            if let prefix = prefixes[event.keyCode] { setBlockPrefix(prefix); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘Intro: marca o desmarca la casilla de la línea en la que está el cursor.
    private func toggleCheckbox() {
        let (range, line) = currentLine()
        let ns = line as NSString
        guard let m = Self.checkbox.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return }
        let mark = m.range(at: 1)
        let now = ns.substring(with: mark) == " " ? "x" : " "
        let target = NSRange(location: range.location + mark.location, length: 1)
        let caret = selectedRange()
        guard shouldChangeText(in: target, replacementString: now) else { return }
        textStorage?.replaceCharacters(in: target, with: now)
        didChangeText()
        setSelectedRange(caret)
    }
    private static let checkbox = try! NSRegularExpression(pattern: #"^\s*[-*+] \[([ xX])\] "#)

    // MARK: Menú «/»

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // Escribir detrás de una imagen empieza una línea nueva debajo: la imagen no se mezcla con texto.
        var string = string
        if let typed = string as? String, !typed.hasPrefix("\n"), selectedRange().length == 0,
           let image = imageLine(at: selectedRange().location), selectedRange().location == NSMaxRange(image) {
            string = "\n" + typed
        }
        // Escribir con el cursor en un separador escribe en la línea de debajo: la raya no se convierte en texto.
        if let typed = string as? String, !typed.hasPrefix("\n"), typed != "-", selectedRange().length == 0 {
            let (range, line) = currentLine()
            if line.count >= 3, line.allSatisfy({ $0 == "-" }) {
                let ns = self.string as NSString
                let lineEnd = range.location + (line as NSString).length
                let next = NSMaxRange(range)
                var nextEmpty = false
                if next > lineEnd, next <= ns.length {
                    let after = next < ns.length ? ns.lineRange(for: NSRange(location: next, length: 0)) : NSRange(location: next, length: 0)
                    nextEmpty = ns.substring(with: after).trimmingCharacters(in: .newlines).isEmpty
                }
                if nextEmpty { setSelectedRange(NSRange(location: next, length: 0)) }
                else { setSelectedRange(NSRange(location: lineEnd, length: 0)); string = "\n" + typed }
            }
        }
        // Escribir encima de una selección que pilla símbolos escondidos: primero se borra sin romper el formato.
        let chosen = selectedRange()
        if chosen.length > 0, replacementRange.location == NSNotFound || replacementRange == chosen, touchesMarks(chosen) {
            eraseKeepingMarks(chosen, caret: chosen.location)
            typing = true
            super.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            typing = true
            super.insertText(string, replacementRange: replacementRange)
        }
        typing = false
        // «@» o «[[»: el menú para enlazar una página.
        PagePicker.shared.typed(string, in: self)
        if (string as? String) == "-" {
            // Tres guiones seguidos en una línea vacía: se convierten en una raya y se sigue escribiendo debajo.
            let (range, line) = currentLine()
            if line == "---", selectedRange().location == range.location + 3 { super.insertNewline(nil) }
            return
        }
        guard (string as? String) == "/" else { return }
        let (range, line) = currentLine()
        let before = (line as NSString).substring(to: max(0, selectedRange().location - range.location - 1))
        if before.trimmingCharacters(in: .whitespaces).isEmpty { showSlashMenu(slashAt: selectedRange().location - 1) }
    }

    private struct Block { let title: String; let symbol: String; let snippet: String; var cursorBack = 0 }
    private static let blocks: [Block] = [
        Block(title: "Texto", symbol: "text.alignleft", snippet: ""),
        Block(title: "Título grande", symbol: "textformat.size.larger", snippet: "# "),
        Block(title: "Título mediano", symbol: "textformat.size", snippet: "## "),
        Block(title: "Título pequeño", symbol: "textformat.size.smaller", snippet: "### "),
        Block(title: "Lista", symbol: "list.bullet", snippet: "- "),
        Block(title: "Lista numerada", symbol: "list.number", snippet: "1. "),
        Block(title: "Casillas", symbol: "checklist", snippet: "- [ ] "),
        Block(title: "Cita", symbol: "text.quote", snippet: "> "),
        Block(title: "Código", symbol: "chevron.left.forwardslash.chevron.right", snippet: "```\n\n```", cursorBack: 4),
        Block(title: "Separador", symbol: "minus", snippet: "---\n"),
    ]
    private var slashLocation = 0
    private static let embedKinds: [EmbedKind] = [.table, .database, .budget, .page, .board, .whiteboard, .folder, .app, .web, .recent, .box, .toggle, .callout, .week]

    private func showSlashMenu(slashAt location: Int) {
        slashLocation = location
        let menu = NSMenu()
        for (i, b) in Self.blocks.enumerated() {
            let item = NSMenuItem(title: b.title, action: #selector(pickBlock(_:)), keyEquivalent: "")
            item.tag = i
            item.target = self
            item.image = NSImage(systemSymbolName: b.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        // Las etiquetas de `pickEmbed` siguen el orden de `embedKinds`.
        func embed(_ title: String, _ symbol: String, _ kind: EmbedKind) {
            let item = NSMenuItem(title: title, action: #selector(pickEmbed(_:)), keyEquivalent: "")
            item.tag = Self.embedKinds.firstIndex(of: kind) ?? 0
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if onInsertBlock != nil {
            embed("Desplegable", "chevron.right.square", .toggle)
            embed("Destacado", "lightbulb", .callout)
            embed("Cubo", "shippingbox", .box)
        }
        let img = NSMenuItem(title: "Imagen…", action: #selector(pickImage(_:)), keyEquivalent: "")
        img.target = self
        img.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        menu.addItem(img)
        if onInsertBlock != nil {
            menu.addItem(.separator())
            embed("Página", "doc", .page)
            embed("Tabla", "tablecells", .table)
            embed("Semana en blanco", "calendar", .week)
            embed("Base de datos", "square.grid.3x2", .database)
            embed("Tablero", "rectangle.split.3x1", .board)
            embed("Cuentas", "eurosign.circle", .budget)
            embed("Pizarra", "scribble.variable", .whiteboard)
            embed("Editado hace poco", "clock", .recent)
            menu.addItem(.separator())
            embed("Carpeta o archivo…", "folder", .folder)
            embed("Programa…", "app", .app)
            embed("Enlace web…", "link", .web)
        }
        var caret = firstRect(forCharacterRange: NSRange(location: location, length: 1), actualRange: nil)
        if let w = window {
            caret = w.convertFromScreen(caret)
            let p = convert(caret.origin, from: nil)
            menu.popUp(positioning: nil, at: NSPoint(x: p.x, y: p.y + (isFlipped ? 4 : -4)), in: self)
        }
    }

    private func replaceSlash(with text: String, cursorBack: Int = 0) {
        let r = NSRange(location: slashLocation, length: 1)
        guard r.upperBound <= (string as NSString).length, (string as NSString).substring(with: r) == "/" else { return }
        if shouldChangeText(in: r, replacementString: text) {
            textStorage?.replaceCharacters(in: r, with: text)
            didChangeText()
            setSelectedRange(NSRange(location: r.location + (text as NSString).length - cursorBack, length: 0))
        }
    }

    @objc private func pickBlock(_ sender: NSMenuItem) {
        slashPicked = true
        let b = Self.blocks[sender.tag]
        // El código es un bloque propio (una caja con su lenguaje), no texto con comillas.
        if b.title == "Código", onInsertBlock != nil {
            let r = NSRange(location: slashLocation, length: 1)
            guard r.upperBound <= (string as NSString).length, (string as NSString).substring(with: r) == "/" else { return }
            if shouldChangeText(in: r, replacementString: "") {
                textStorage?.replaceCharacters(in: r, with: "")
                didChangeText()
            }
            let location = slashLocation
            DispatchQueue.main.async { [weak self] in self?.onInsertBlock?(.code, location) }
            return
        }
        replaceSlash(with: b.snippet, cursorBack: b.cursorBack)
    }

    /// Tabla o base de datos: se quita la «/» y la página parte el texto en ese punto para meter el bloque.
    @objc private func pickEmbed(_ sender: NSMenuItem) {
        slashPicked = true
        let r = NSRange(location: slashLocation, length: 1)
        guard r.upperBound <= (string as NSString).length, (string as NSString).substring(with: r) == "/" else { return }
        if shouldChangeText(in: r, replacementString: "") {
            textStorage?.replaceCharacters(in: r, with: "")
            didChangeText()
        }
        let kind = Self.embedKinds[min(max(sender.tag, 0), Self.embedKinds.count - 1)]
        let location = slashLocation
        DispatchQueue.main.async { [weak self] in self?.onInsertBlock?(kind, location) }
    }

    @objc private func pickImage(_ sender: Any?) {
        slashPicked = true
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
              let path = saveImage?(data, url.lastPathComponent) else { return }
        replaceSlash(with: "![\(url.deletingPathExtension().lastPathComponent)](\(path))\n")
    }

    // Pegar una imagen (captura de pantalla, foto copiada…) la guarda en adjuntos/.
    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first, NSImage(contentsOf: url) != nil,
           let data = try? Data(contentsOf: url), let path = saveImage?(data, url.lastPathComponent) {
            insertText("![\(url.deletingPathExtension().lastPathComponent)](\(path))\n", replacementRange: selectedRange())
            return
        }
        if pb.string(forType: .string) == nil, let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]), let path = saveImage?(png, "imagen.png") {
            insertText("![imagen](\(path))\n", replacementRange: selectedRange())
            return
        }
        // Markdown con bloques (copiado de varios bloques, o una tabla de otro sitio): se monta ya como bloques.
        if let onPasteBlocks, let md = pb.string(forType: .string), PagePieces.hasBlocks(md) {
            Journal.log("Texto: pega Markdown con bloques (\(md.components(separatedBy: "\n").count) líneas)")
            onPasteBlocks(md, selectedRange())
            return
        }
        pasteAsPlainText(sender)
    }
}

/// Apunta qué parte del texto se ha cambiado desde el último formato (letras, no estilos): solo ahí se rehace.
final class EditTracker: NSObject, NSTextStorageDelegate {
    let memory = MarkdownStyler.Memory()

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        memory.touch(editedRange, delta: delta)
    }
}
