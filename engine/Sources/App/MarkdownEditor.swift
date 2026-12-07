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
        if tv.isEditable != editable { tv.isEditable = editable }
        if tv.compactWhenEmpty != compactWhenEmpty { tv.compactWhenEmpty = compactWhenEmpty; tv.invalidateIntrinsicContentSize() }
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            if tv.string != text { tv.setMarkdown(text) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: MarkdownTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 680
        return CGSize(width: width, height: tv.height(forWidth: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        var lastToken = 0
        init(_ p: MarkdownEditor) { parent = p }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? MarkdownTextView else { return }
            tv.restyle()
            tv.invalidateIntrinsicContentSize()
            parent.text = tv.string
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

    // MARK: Soltar cosas del Finder

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isEditable && !droppedFiles(sender).isEmpty ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isEditable && !droppedFiles(sender).isEmpty ? .copy : super.draggingUpdated(sender)
    }

    /// Una imagen soltada se pone como imagen; una carpeta, un archivo o un programa, como enlace a él.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = droppedFiles(sender)
        guard isEditable, !files.isEmpty else { return super.performDragOperation(sender) }
        var links: [URL] = []
        for url in files {
            let isImage = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
            if isImage, let data = try? Data(contentsOf: url), let path = saveImage?(data, url.lastPathComponent) {
                let at = min(characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil)), (string as NSString).length)
                let text = "\n![\(url.deletingPathExtension().lastPathComponent)](\(path))\n"
                if shouldChangeText(in: NSRange(location: at, length: 0), replacementString: text) {
                    textStorage?.replaceCharacters(in: NSRange(location: at, length: 0), with: text)
                    didChangeText()
                }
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
    private var activeLine: NSRange?
    private var focused = false
    private let hider = GlyphHider()

    /// Con «defaults write com.alvidinote.app depurar -bool YES» se apuntan los clics en build/app.log.
    static let debug = UserDefaults.standard.bool(forKey: "depurar")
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
        let width = max(200, (textContainer?.size.width ?? 680))
        styledWidth = width
        let ns = string as NSString
        activeLine = focused ? ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0)) : nil
        lastInlineKey = inlineKey()
        let result = MarkdownStyler.apply(storage, maxImageWidth: width, activeLine: activeLine,
                                          selection: focused ? selectedRange() : nil,
                                          loadImage: { [weak self] path in self?.image(for: path) })
        images = result.images
        checkboxes = result.checkboxes
        decor = result.decor
        typingAttributes = MarkdownStyler.base
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focused = true; DispatchQueue.main.async { [weak self] in self?.restyle() } }
        if ok, compactWhenEmpty { invalidateIntrinsicContentSize() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok, FormatBar.shared.owner === self { FormatBar.shared.hide() }
        if ok { focused = false; DispatchQueue.main.async { [weak self] in self?.restyle() } }
        if ok, compactWhenEmpty { invalidateIntrinsicContentSize() }
        return ok
    }

    private var lastInlineKey = ""
    private var lastCaret = 0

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
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting else { return }
        lastCaret = selectedRange().location
        updateFormatBar()
        guard focused else { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        if line != activeLine || inlineKey() != lastInlineKey { DispatchQueue.main.async { [weak self] in self?.restyle() } }
    }

    /// Borrar al principio de un título, una lista o una cita lo convierte en texto normal.
    override func deleteForward(_ sender: Any?) {
        if string.isEmpty, let onDeleteEmpty { onDeleteEmpty(); return }
        super.deleteForward(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        // Borrar en un hueco vacío entre dos bloques lo quita, como en Notion.
        if string.isEmpty, let onDeleteEmpty { onDeleteEmpty(); return }
        let sel = selectedRange()
        if sel.length == 0, let zone = prefixZone(at: sel.location), sel.location == NSMaxRange(zone) {
            if shouldChangeText(in: zone, replacementString: "") {
                textStorage?.replaceCharacters(in: zone, with: "")
                didChangeText()
            }
            return
        }
        super.deleteBackward(sender)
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
        if newWindow == nil, let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    // Los clics en el margen (el «+» y la flecha) se recogen aquí directamente: por el camino normal
    // no llegaban a esta vista, y por eso ni el «+» ni arrastrar la flecha hacían nada.
    private var clickMonitor: Any?

    /// Todos los trozos de texto vivos, para poder soltar una línea en otro trozo de la misma página.
    private static let live = NSHashTable<MarkdownTextView>.weakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.live.add(self) } else { Self.live.remove(self) }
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
        if Self.debug { FileHandle.standardError.write(Data("DEPURAR margen x=\(Int(p.x)) y=\(Int(p.y)) linea=\(line) bounds=\(bounds) frame=\(frame) visible=\(visibleRect)\n".utf8)) }
        if p.x < Self.plusEdge {
            _ = window?.nextEvent(matching: [.leftMouseUp])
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
        let width = proposed >= 160 ? proposed : (bounds.width >= 160 ? bounds.width : 680)
        let target = containerWidth(forViewWidth: width)
        if abs(tc.size.width - target) > 0.5 {
            tc.size = NSSize(width: target, height: CGFloat.greatestFiniteMagnitude)
            if abs(lastWidth - width) > 40 { lastWidth = width; restyle() }
        }
        lm.ensureLayout(for: tc)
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
        return max(30, ceil(used + textContainerInset.height * 2 + 4))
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
        // Asa ⋮⋮ de la línea bajo el ratón y línea de destino al arrastrar
        // Color de fondo de las líneas que lo llevan
        if let lm = layoutManager, let tc = textContainer {
            let length = (string as NSString).length
            for (r, name) in decor.tints where r.location < length && NSMaxRange(r) <= length {
                let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                let box = lm.boundingRect(forGlyphRange: g, in: tc)
                NSColor(SimpleTable.tint(name)).withAlphaComponent(0.2).setFill()
                NSBezierPath(roundedRect: NSRect(x: textContainerInset.width - 5, y: box.minY + textContainerInset.height,
                                                 width: bounds.width - textContainerInset.width * 2 + 10, height: max(box.height - 2, 8)),
                             xRadius: 4, yRadius: 4).fill()
            }
        }
        // Bloques de código: una caja, como en Notion
        if let lm = layoutManager, let tc = textContainer {
            let length = (string as NSString).length
            for r in decor.codeBlocks where r.length > 0 && NSMaxRange(r) <= length {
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
        if isEditable, let h = hoverLine, let r = handleRect(h) {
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
        for r in decor.bullets {
            guard let b = charRect(r) else { continue }
            let d: CGFloat = 5.5
            NSBezierPath(ovalIn: NSRect(x: b.midX - d / 2, y: b.midY - d / 2 + 0.5, width: d, height: d)).fill()
        }
        // Casillas de tareas
        for (r, checked) in decor.boxes {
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
        for r in decor.quotes {
            guard let l = lineRect(forChars: r) else { continue }
            NSBezierPath(rect: NSRect(x: textContainerInset.width, y: l.minY + 1, width: 3, height: l.height - 2)).fill()
        }
        // Separadores
        NSColor.separatorColor.setFill()
        for r in decor.dividers {
            guard let l = lineRect(forChars: r) else { continue }
            NSBezierPath(rect: NSRect(x: textContainerInset.width, y: l.midY, width: bounds.width - textContainerInset.width * 2, height: 1)).fill()
        }
        for (r, url) in imageRects() where r.intersects(rect) {
            guard let img = imageCache[url.path] else { continue }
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

    // Las líneas del texto y dónde empieza cada una se calculan una vez por cambio, no en cada movimiento del ratón.
    private var cachedLines: [String] = []
    private var cachedStarts: [Int] = []
    private var cachedLength = -1

    private func refreshLineCache() {
        let length = textStorage?.length ?? 0
        guard length != cachedLength || cachedLines.isEmpty else { return }
        cachedLength = length
        cachedLines = string.components(separatedBy: "\n")
        cachedStarts = []
        cachedStarts.reserveCapacity(cachedLines.count)
        var loc = 0
        for l in cachedLines { cachedStarts.append(loc); loc += (l as NSString).length + 1 }
    }

    override func didChangeText() {
        cachedLength = -1
        super.didChangeText()
    }

    private var lines: [String] { refreshLineCache(); return cachedLines }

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
        if p.x < Self.gutter { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if dropBoundary == nil { hoverLine = nil }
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
    private func handleMouseDown(_ event: NSEvent, line: Int) {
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
        guard dragging else { showLineMenu(line, at: start); return }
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
        guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return false }
        let clip = scroll.contentView
        let p = clip.convert(mouseInWindow, from: nil)
        let bounds = clip.bounds
        let zone: CGFloat = 56
        // Distancia al borde de arriba y al de abajo tal como se ven en pantalla.
        let toTop = clip.isFlipped ? p.y - bounds.minY : bounds.maxY - p.y
        let toBottom = clip.isFlipped ? bounds.maxY - p.y : p.y - bounds.minY
        var step: CGFloat = 0
        if toBottom < zone { step = min(26, (zone - toBottom) * 0.35 + 2) }
        else if toTop < zone { step = -min(26, (zone - toTop) * 0.35 + 2) }
        guard step != 0 else { return false }
        var origin = bounds.origin
        origin.y += clip.isFlipped ? step : -step
        let limit = max(0, doc.frame.height - bounds.height)
        origin.y = min(max(0, origin.y), limit)
        guard abs(origin.y - bounds.origin.y) > 0.5 else { return false }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        return true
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

    private static let turnInto: [(String, String, String)] = [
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
        var l = ls[menuLine]
        let ns = l as NSString
        if let m = MarkdownStyler.tint.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) { l = ns.substring(to: m.range.location) }
        if s.tag >= 0, s.tag < SimpleTable.palette.count { l += " {\(SimpleTable.palette[s.tag].0)}" }
        ls[menuLine] = l
        replaceAll(ls, caretLine: min(menuLine + 1, ls.count - 1))
    }
    @objc private func lineUp(_ s: Any?) { if menuLine > 0 { moveLine(menuLine, toBoundary: menuLine - 1) } }
    @objc private func lineDown(_ s: Any?) { if menuLine < lines.count - 1 { moveLine(menuLine, toBoundary: menuLine + 2) } }
    @objc private func lineTurn(_ s: NSMenuItem) {
        var ls = lines
        guard ls.indices.contains(menuLine) else { return }
        let l = ls[menuLine] as NSString
        let m = Self.blockPrefix.firstMatch(in: l as String, range: NSRange(location: 0, length: l.length))
        let indent = m.map { l.substring(with: $0.range(at: 1)) } ?? ""
        let rest = l.substring(from: m?.range.length ?? 0)
        ls[menuLine] = indent + Self.turnInto[s.tag].2 + rest
        replaceAll(ls, caretLine: menuLine)
    }

    // ⌘⇧↑ / ⌘⇧↓ (o ⌥⇧↑ / ⌥⇧↓) mueven la línea actual
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
        if let sv = enclosingScrollView { sv.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    // MARK: Ratón: casillas e imágenes

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if Self.debug { FileHandle.standardError.write(Data("DEPURAR mouseDown x=\(Int(p.x)) y=\(Int(p.y)) linea=\(String(describing: lineIndex(atPoint: p)))\n".utf8)) }
        if isEditable, p.x < Self.gutter - 2, let line = lineIndex(atPoint: p) {
            gutterClick(event, at: p, line: line)
            return
        }
        for (r, url) in imageRects() where r.contains(p) {
            if event.clickCount >= 1 { NSWorkspace.shared.open(url) }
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
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for (r, _) in imageRects() { addCursorRect(r, cursor: .pointingHand) }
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
    @objc func toggleBoldMarkdown(_ sender: Any?) { wrap("**") }
    @objc func toggleItalicMarkdown(_ sender: Any?) { wrap("*") }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "b": wrap("**"); return true
        case "i": wrap("*"); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Menú «/»

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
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
    private static let embedKinds: [EmbedKind] = [.table, .database, .budget, .page, .board, .whiteboard, .folder, .app, .web, .recent, .box, .toggle, .callout]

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
        pasteAsPlainText(sender)
    }
}

// MARK: - Estilos

enum MarkdownStyler {
    static var bodyFont: NSFont { .systemFont(ofSize: MarkdownTextView.bodySize) }
    static var paragraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        // Las mismas proporciones que Notion: renglones holgados y aire entre párrafos, para leer cómodo.
        p.lineSpacing = 5.5
        p.paragraphSpacing = 14
        return p
    }
    static var base: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
    static let heading = rx(#"^(#{1,6}) "#)
    static let task = rx(#"^(\s*)([-*+] \[([ xX])\]) "#)
    static let bullet = rx(#"^(\s*)([-*+]) "#)
    static let number = rx(#"^(\s*)(\d+\.) "#)
    static let quote = rx(#"^(> ?)"#)
    static let divider = rx(#"^(-{3,}|\*{3,})\s*$"#)
    static let image = rx(#"^!\[([^\]]*)\]\(([^)\s]+)\)\s*$"#)
    static let bold = rx(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italic = rx(#"(?<![*\w])([*_])(?=\S)([^*_\n]+?)(?<=\S)\1(?![*\w])"#)
    static let code = rx(#"`([^`\n]+)`"#)
    static let link = rx(#"(?<!!)\[([^\]]+)\]\(([^)\s]+)\)"#)
    static let strike = rx(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    /// Un trozo de texto con color, como los resaltados de Notion: «{{blue|texto}}» (letra) o «{{blue_bg|texto}}» (fondo).
    static let inlineColor = rx(#"\{\{(gray|brown|orange|yellow|green|teal|blue|purple|pink|red)(_bg)?\|(.+?)\}\}"#)

    static func inkColor(_ name: String) -> NSColor { name == "gray" ? .secondaryLabelColor : NSColor(Theme.option(name == "teal" ? "green" : name)) }
    static func washColor(_ name: String) -> NSColor { NSColor(SimpleTable.tint(name)).withAlphaComponent(0.28) }
    /// Color de fondo de una línea: se escribe al final, «texto {blue}».
    static let tint = rx(#" ?\{(gray|brown|orange|yellow|green|teal|blue|purple|pink|red)\}[ \t]*$"#)

    struct Decorations {
        var bullets: [NSRange] = []
        var boxes: [(NSRange, Bool)] = []
        var quotes: [NSRange] = []
        var dividers: [NSRange] = []
        var tints: [(NSRange, String)] = []
        var codeBlocks: [NSRange] = []
    }

    struct Result {
        var images: [(range: NSRange, url: URL, size: CGSize)] = []
        var checkboxes: [(range: NSRange, checked: Bool)] = []
        var decor = Decorations()
    }

    static func apply(_ target: NSTextStorage, maxImageWidth: CGFloat, activeLine: NSRange?, selection: NSRange? = nil, loadImage: (String) -> (NSImage, URL)?) -> Result {
        var result = Result()
        // Se calcula el formato en una copia y luego solo se llevan al texto las líneas que han cambiado:
        // así escribir o mover el cursor no obliga a recolocar toda la página.
        let storage = NSMutableAttributedString(string: target.string)
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        let marker = NSColor.tertiaryLabelColor
        let mono = NSFont.monospacedSystemFont(ofSize: MarkdownTextView.bodySize - 1.5, weight: .regular)
        let codeBG = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)

        storage.beginEditing()
        storage.setAttributes(base, range: full)

        var inFence = false
        var fenceStart: Int?
        var location = 0
        while location < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            var content = lineRange
            if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
            let line = ns.substring(with: content)
            let local = NSRange(location: 0, length: (line as NSString).length)
            func abs(_ r: NSRange) -> NSRange { NSRange(location: content.location + r.location, length: r.length) }
            // La línea con el cursor enseña su Markdown; las demás lo esconden.
            let raw = activeLine.map { NSIntersectionRange($0, lineRange).length > 0 || $0.location == lineRange.location } ?? false
            // Los símbolos de bloque (#, -, >) no se enseñan nunca: el título es un título, como en Notion.
            // Al principio de la línea no se pueden «anular» las letras (el sistema dejaría de tratarla como inicio de párrafo
            // y se perderían el espacio de arriba y la sangría): se encogen hasta no ocupar nada.
            func hide(_ r: NSRange, always: Bool = false) {
                guard (always || !raw) && r.length > 0 else { return }
                if always { storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear], range: abs(r)) }
                else { storage.addAttribute(.mdHide, value: true, range: abs(r)) }
            }
            func clear(_ r: NSRange, always: Bool = false) { if (always || !raw) && r.length > 0 { storage.addAttribute(.foregroundColor, value: NSColor.clear, range: abs(r)) } }
            // Los de negrita, cursiva, enlace… solo aparecen mientras el cursor toca ese trozo.
            func touched(_ span: NSRange) -> Bool {
                guard raw, let sel = selection else { return false }
                let a = abs(span)
                return sel.location <= NSMaxRange(a) && NSMaxRange(sel) >= a.location
            }
            func hideIn(_ r: NSRange, _ span: NSRange) {
                if !touched(span) && r.length > 0 { storage.addAttribute(.mdHide, value: true, range: abs(r)) }
            }

            // Bloques de código ```
            if line.hasPrefix("```") {
                inFence.toggle()
                let opening = inFence
                if opening { fenceStart = lineRange.location }
                else if let start = fenceStart { result.decor.codeBlocks.append(NSRange(location: start, length: NSMaxRange(lineRange) - start)); fenceStart = nil }
                let edge = NSMutableParagraphStyle()
                edge.firstLineHeadIndent = 14; edge.headIndent = 14
                // La línea de arriba (con el lenguaje) y la de abajo hacen de margen interior de la caja.
                edge.paragraphSpacingBefore = opening ? 10 : 0
                edge.minimumLineHeight = opening ? 24 : 12
                edge.maximumLineHeight = opening ? 24 : 12
                edge.paragraphSpacing = opening ? 0 : 14
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
                                       .paragraphStyle: edge], range: lineRange)
                // Fuera de la línea no se ven las comillas: arriba queda solo el lenguaje (si lo hay).
                if !raw { hide(NSRange(location: 0, length: min(3, local.length)), always: true) }
                continue
            }
            if inFence {
                let body = NSMutableParagraphStyle()
                body.firstLineHeadIndent = 14; body.headIndent = 14; body.tailIndent = -14
                body.lineSpacing = 2; body.paragraphSpacing = 1
                storage.addAttributes([.font: mono, .paragraphStyle: body], range: lineRange)
                continue
            }

            let para = NSMutableParagraphStyle()
            para.setParagraphStyle(paragraph)

            if let m = tint.firstMatch(in: line, range: local) {
                result.decor.tints.append((lineRange, (line as NSString).substring(with: m.range(at: 1))))
                hide(m.range)
            }

            if let m = heading.firstMatch(in: line, range: local) {
                let level = m.range(at: 1).length
                let sizes: [CGFloat] = [30, 24, 20, 17, 16, 16]
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: sizes[level - 1], weight: level == 1 ? .bold : .semibold), range: lineRange)
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range(at: 1)))
                hide(NSRange(location: 0, length: m.range.length), always: true)
                para.paragraphSpacingBefore = level == 1 ? 34 : (level == 2 ? 26 : 18)
                // Un título vacío conserva su altura (y el cursor, su tamaño).
                para.minimumLineHeight = ceil(sizes[level - 1] * 1.22)
                para.paragraphSpacing = 10
            } else if let m = task.firstMatch(in: line, range: local) {
                let checked = (line as NSString).substring(with: m.range(at: 3)) != " "
                let boxRange = NSRange(location: m.range(at: 2).location + m.range(at: 2).length - 3, length: 3)
                result.checkboxes.append((abs(boxRange), checked))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range(at: 2)))
                storage.addAttributes([.foregroundColor: checked ? NSColor.secondaryLabelColor : Theme.greenNS,
                                       .font: NSFont.monospacedSystemFont(ofSize: MarkdownTextView.bodySize - 1, weight: .semibold)], range: abs(boxRange))
                if checked {
                    let rest = NSRange(location: m.range.length, length: local.length - m.range.length)
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: abs(rest))
                }
                hide(NSRange(location: m.range(at: 1).length, length: boxRange.location - m.range(at: 1).length), always: true)
                clear(boxRange, always: true)
                result.decor.boxes.append((abs(boxRange), checked))
                indent(para, line, m.range.length)
            } else if let m = bullet.firstMatch(in: line, range: local) ?? number.firstMatch(in: line, range: local) {
                storage.addAttributes([.foregroundColor: Theme.greenNS, .font: NSFont.systemFont(ofSize: MarkdownTextView.bodySize, weight: .bold)], range: abs(m.range(at: 2)))
                let marker2 = (line as NSString).substring(with: m.range(at: 2))
                if ["-", "*", "+"].contains(marker2) {
                    clear(m.range(at: 2), always: true)
                    result.decor.bullets.append(abs(m.range(at: 2)))
                }
                indent(para, line, m.range.length)
            } else if let m = quote.firstMatch(in: line, range: local) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
                storage.addAttribute(.foregroundColor, value: Theme.yellowNS, range: abs(m.range(at: 1)))
                clear(m.range(at: 1), always: true); result.decor.quotes.append(lineRange)
                para.firstLineHeadIndent = 4
                para.headIndent = 14
                let italicFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
                storage.addAttribute(.font, value: italicFont, range: abs(NSRange(location: m.range.length, length: local.length - m.range.length)))
            } else if divider.firstMatch(in: line, range: local) != nil {
                storage.addAttribute(.foregroundColor, value: marker, range: lineRange)
                if !raw { clear(local); result.decor.dividers.append(lineRange) }
            } else if let m = image.firstMatch(in: line, range: local) {
                let path = (line as NSString).substring(with: m.range(at: 2))
                storage.addAttributes([.foregroundColor: marker, .font: NSFont.systemFont(ofSize: 11)], range: lineRange)
                if let pair = loadImage(path), pair.0.size.width > 0 {
                    let img = pair.0, url = pair.1
                    // «![texto|640](…)»: la imagen se ve con ese ancho (como en Notion), sin pasar del ancho de la página.
                    // Sin ancho declarado, a su tamaño, con un tope para que una foto enorme no se coma la página.
                    let alt = (line as NSString).substring(with: m.range(at: 1))
                    let declared: CGFloat? = alt.contains("|") ? alt.split(separator: "|").last.flatMap { Double($0) }.map { CGFloat($0) } : nil
                    let size: CGSize
                    if let declared, declared >= 16 {
                        let w = min(declared, maxImageWidth)
                        size = CGSize(width: w, height: w * img.size.height / img.size.width)
                    } else {
                        let w = min(img.size.width, min(maxImageWidth, 620))
                        let h = min(w * img.size.height / img.size.width, 460)
                        size = CGSize(width: h < w * img.size.height / img.size.width ? h * img.size.width / img.size.height : w, height: h)
                    }
                    result.images.append((abs(local), url, size))
                    hide(local)
                    para.paragraphSpacing = size.height + 16
                }
            } else if line.hasPrefix("|") {
                storage.addAttribute(.font, value: mono, range: lineRange)
            }
            storage.addAttribute(.paragraphStyle, value: para, range: lineRange)

            // Estilos dentro de la línea
            for m in code.matches(in: line, range: local) {
                storage.addAttributes([.font: mono, .backgroundColor: codeBG], range: abs(m.range))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 1, length: 1), m.range)
            }
            for m in bold.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask), range: sub) }
                }
                let ml = m.range(at: 1).length
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: ml)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - ml, length: ml)))
                hideIn(NSRange(location: m.range.location, length: ml), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - ml, length: ml), m.range)
            }
            for m in italic.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask), range: sub) }
                }
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 1, length: 1), m.range)
            }
            for m in inlineColor.matches(in: line, range: local) {
                let name = (line as NSString).substring(with: m.range(at: 1))
                let inner = m.range(at: 3)
                if m.range(at: 2).location != NSNotFound {
                    storage.addAttribute(.backgroundColor, value: washColor(name), range: abs(inner))
                } else {
                    storage.addAttribute(.foregroundColor, value: inkColor(name), range: abs(inner))
                }
                let head = NSRange(location: m.range.location, length: inner.location - m.range.location)
                let tail = NSRange(location: NSMaxRange(inner), length: 2)
                storage.addAttribute(.foregroundColor, value: marker, range: abs(head))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(tail))
                hideIn(head, m.range)
                hideIn(tail, m.range)
            }
            for m in strike.matches(in: line, range: local) {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: abs(m.range))
                hideIn(NSRange(location: m.range.location, length: 2), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 2, length: 2), m.range)
            }
            if let m = tint.firstMatch(in: line, range: local) {
                storage.addAttributes([.foregroundColor: marker, .font: NSFont.systemFont(ofSize: 11)], range: abs(m.range))
            }
            for m in link.matches(in: line, range: local) {
                let target = (line as NSString).substring(with: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range))
                if let url = URL(string: target), url.scheme != nil {
                    storage.addAttribute(.link, value: url, range: abs(m.range(at: 1)))
                } else {
                    storage.addAttribute(.foregroundColor, value: Theme.greenNS, range: abs(m.range(at: 1)))
                }
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))), m.range)
            }
        }
        if let start = fenceStart { result.decor.codeBlocks.append(NSRange(location: start, length: ns.length - start)) }
        storage.endEditing()
        target.beginEditing()
        var at = 0
        while at < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(lineRange)
            if !storage.attributedSubstring(from: lineRange).isEqual(to: target.attributedSubstring(from: lineRange)) {
                storage.enumerateAttributes(in: lineRange) { attrs, range, _ in target.setAttributes(attrs, range: range) }
            }
        }
        target.endEditing()
        return result
    }

    private static func indent(_ para: NSMutableParagraphStyle, _ line: String, _ prefixLength: Int) {
        let prefix = String(line.prefix(prefixLength))
        let width = (prefix as NSString).size(withAttributes: [.font: bodyFont]).width
        para.headIndent = width
        para.paragraphSpacing = 7
    }
}


extension NSAttributedString.Key {
    /// Caracteres de Markdown que no se dibujan (fuera de la línea que se está editando).
    static let mdHide = NSAttributedString.Key("alvidinote.mdHide")
}

/// Esconde los caracteres marcados con .mdHide sin quitarlos del texto: el archivo sigue siendo Markdown.
final class GlyphHider: NSObject, NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        var newProps: [NSLayoutManager.GlyphProperty] = []
        newProps.reserveCapacity(count)
        var changed = false
        for i in 0..<count {
            var p = props[i]
            let ci = charIndexes[i]
            if ci < storage.length, storage.attribute(.mdHide, at: ci, effectiveRange: nil) != nil {
                p = .null
                changed = true
            }
            newProps.append(p)
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: newProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return count
    }
}


// MARK: - Barra de formato

/// La barrita que aparece encima del texto seleccionado: negrita, cursiva, títulos…
final class FormatBar: NSPanel {
    enum Kind: Int { case bold, italic, strike, code, h1, h2, h3, text, list, task, quote }

    static let shared = FormatBar()
    private(set) weak var owner: MarkdownTextView?

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        func button(_ title: String, _ kind: Kind, font: NSFont, help: String) {
            let b = NSButton(title: title, target: self, action: #selector(pick(_:)))
            b.isBordered = false
            b.tag = kind.rawValue
            b.font = font
            b.toolTip = help
            b.refusesFirstResponder = true
            b.contentTintColor = .labelColor
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            stack.addArrangedSubview(b)
        }
        func gap() {
            let line = NSBox()
            line.boxType = .separator
            stack.addArrangedSubview(line)
            line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        }
        let size: CGFloat = 13
        button("B", .bold, font: .systemFont(ofSize: size, weight: .bold), help: "Negrita (⌘B)")
        button("I", .italic, font: NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask), help: "Cursiva (⌘I)")
        button("S", .strike, font: .systemFont(ofSize: size), help: "Tachado")
        button("</>", .code, font: .monospacedSystemFont(ofSize: 11, weight: .medium), help: "Código")
        gap()
        button("H1", .h1, font: .systemFont(ofSize: 12, weight: .semibold), help: "Título grande")
        button("H2", .h2, font: .systemFont(ofSize: 12, weight: .semibold), help: "Título mediano")
        button("H3", .h3, font: .systemFont(ofSize: 12, weight: .semibold), help: "Título pequeño")
        button("Texto", .text, font: .systemFont(ofSize: 12), help: "Texto normal")
        gap()
        button("• Lista", .list, font: .systemFont(ofSize: 12), help: "Lista")
        button("☐ Tarea", .task, font: .systemFont(ofSize: 12), help: "Tarea")
        button("❝ Cita", .quote, font: .systemFont(ofSize: 12), help: "Cita")

        let glass = NSVisualEffectView()
        glass.material = .menu
        glass.state = .active
        glass.blendingMode = .behindWindow
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 8
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.separatorColor.cgColor
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.leadingAnchor), stack.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.topAnchor), stack.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        contentView = glass
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func pick(_ sender: NSButton) {
        guard let kind = Kind(rawValue: sender.tag) else { return }
        owner?.applyFormat(kind)
    }

    /// `rect`: la primera línea de la selección, en coordenadas de pantalla.
    func show(for view: MarkdownTextView, at rect: NSRect) {
        guard let host = view.window, let content = contentView else { return }
        owner = view
        let size = content.fittingSize
        var origin = NSPoint(x: rect.minX, y: rect.maxY + 8)
        let area = host.frame.insetBy(dx: 8, dy: 8)
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        if origin.y + size.height > area.maxY - 40 { origin.y = rect.minY - size.height - 8 }
        setFrame(NSRect(origin: origin, size: size), display: true)
        if parent !== host {
            parent?.removeChildWindow(self)
            host.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    func hide() {
        owner = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}
