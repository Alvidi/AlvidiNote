import SwiftUI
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

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MarkdownTextView {
        let tv = MarkdownTextView.make()
        tv.delegate = context.coordinator
        tv.resolveImage = resolveImage
        tv.saveImage = saveImage
        tv.onInsertBlock = onInsertBlock
        tv.setMarkdown(text)
        context.coordinator.lastToken = reloadToken
        return tv
    }

    func updateNSView(_ tv: MarkdownTextView, context: Context) {
        context.coordinator.parent = self
        tv.resolveImage = resolveImage
        tv.saveImage = saveImage
        tv.onInsertBlock = onInsertBlock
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
    private var imageCache: [String: NSImage] = [:]
    private var images: [(range: NSRange, url: URL, size: CGSize)] = []
    private var checkboxes: [(range: NSRange, checked: Bool)] = []
    private var decor = MarkdownStyler.Decorations()
    private var lastWidth: CGFloat = 0
    private var activeLine: NSRange?
    private var focused = false
    private let hider = GlyphHider()

    static let bodySize: CGFloat = 15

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
        tv.textContainerInset = NSSize(width: 0, height: 6)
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
        restyle()
        setSelectedRange(NSRange(location: min(sel.location, (md as NSString).length), length: 0))
        undoManager?.removeAllActions()
        invalidateIntrinsicContentSize()
    }

    /// Vuelve a dar formato. La línea donde está el cursor muestra el Markdown tal cual; el resto se ve limpio, como en Notion.
    func restyle() {
        guard let storage = textStorage else { return }
        let width = max(200, (textContainer?.size.width ?? 680))
        let ns = string as NSString
        activeLine = focused ? ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0)) : nil
        let result = MarkdownStyler.apply(storage, maxImageWidth: min(width, 620), activeLine: activeLine,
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
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { focused = false; DispatchQueue.main.async { [weak self] in self?.restyle() } }
        return ok
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard focused, !stillSelecting else { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        if line != activeLine { DispatchQueue.main.async { [weak self] in self?.restyle() } }
    }

    private func image(for path: String) -> (NSImage, URL)? {
        guard let url = resolveImage?(path) else { return nil }
        if let img = imageCache[url.path] { return (img, url) }
        guard url.isFileURL, let img = NSImage(contentsOf: url) else { return nil }
        imageCache[url.path] = img
        return (img, url)
    }

    // MARK: Tamaño

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 200 }
        if abs(tc.size.width - width) > 0.5 {
            tc.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            if abs(lastWidth - width) > 40 { lastWidth = width; restyle() }
        }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height + lm.extraLineFragmentRect.height
        return max(30, ceil(used + textContainerInset.height * 2 + 4))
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

    private func rect(forChars r: NSRange) -> NSRect? {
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
        // Viñetas
        NSColor.labelColor.setFill()
        for r in decor.bullets {
            guard let b = rect(forChars: r) else { continue }
            let d: CGFloat = 5.5
            NSBezierPath(ovalIn: NSRect(x: b.midX - d / 2, y: b.midY - d / 2 + 0.5, width: d, height: d)).fill()
        }
        // Casillas de tareas
        for (r, checked) in decor.boxes {
            guard let b = rect(forChars: r) else { continue }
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

    // MARK: Ratón: casillas e imágenes

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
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
        let sel = selectedRange()
        let inner = (string as NSString).substring(with: sel)
        let text = marker + (inner.isEmpty ? "texto" : inner) + marker
        if shouldChangeText(in: sel, replacementString: text) {
            textStorage?.replaceCharacters(in: sel, with: text)
            didChangeText()
            setSelectedRange(NSRange(location: sel.location + (marker as NSString).length, length: ((inner.isEmpty ? "texto" : inner) as NSString).length))
        }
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
        Block(title: "Tareas", symbol: "checklist", snippet: "- [ ] "),
        Block(title: "Cita", symbol: "text.quote", snippet: "> "),
        Block(title: "Código", symbol: "chevron.left.forwardslash.chevron.right", snippet: "```\n\n```", cursorBack: 4),
        Block(title: "Separador", symbol: "minus", snippet: "---\n"),
    ]
    private var slashLocation = 0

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
        menu.addItem(.separator())
        if onInsertBlock != nil {
            for (i, e) in [("Tabla", "tablecells"), ("Base de datos", "square.grid.3x2")].enumerated() {
                let item = NSMenuItem(title: e.0, action: #selector(pickEmbed(_:)), keyEquivalent: "")
                item.tag = i
                item.target = self
                item.image = NSImage(systemSymbolName: e.1, accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        let img = NSMenuItem(title: "Imagen…", action: #selector(pickImage(_:)), keyEquivalent: "")
        img.target = self
        img.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        menu.addItem(img)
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
        let b = Self.blocks[sender.tag]
        replaceSlash(with: b.snippet, cursorBack: b.cursorBack)
    }

    /// Tabla o base de datos: se quita la «/» y la página parte el texto en ese punto para meter el bloque.
    @objc private func pickEmbed(_ sender: NSMenuItem) {
        let r = NSRange(location: slashLocation, length: 1)
        guard r.upperBound <= (string as NSString).length, (string as NSString).substring(with: r) == "/" else { return }
        if shouldChangeText(in: r, replacementString: "") {
            textStorage?.replaceCharacters(in: r, with: "")
            didChangeText()
        }
        let kind: EmbedKind = sender.tag == 0 ? .table : .database
        let location = slashLocation
        DispatchQueue.main.async { [weak self] in self?.onInsertBlock?(kind, location) }
    }

    @objc private func pickImage(_ sender: Any?) {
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
        p.lineSpacing = 3
        p.paragraphSpacing = 6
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

    struct Decorations {
        var bullets: [NSRange] = []
        var boxes: [(NSRange, Bool)] = []
        var quotes: [NSRange] = []
        var dividers: [NSRange] = []
    }

    struct Result {
        var images: [(range: NSRange, url: URL, size: CGSize)] = []
        var checkboxes: [(range: NSRange, checked: Bool)] = []
        var decor = Decorations()
    }

    static func apply(_ storage: NSTextStorage, maxImageWidth: CGFloat, activeLine: NSRange?, loadImage: (String) -> (NSImage, URL)?) -> Result {
        var result = Result()
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        let marker = NSColor.tertiaryLabelColor
        let mono = NSFont.monospacedSystemFont(ofSize: MarkdownTextView.bodySize - 1.5, weight: .regular)
        let codeBG = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)

        storage.beginEditing()
        storage.setAttributes(base, range: full)

        var inFence = false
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
            func hide(_ r: NSRange) { if !raw && r.length > 0 { storage.addAttribute(.mdHide, value: true, range: abs(r)) } }
            func clear(_ r: NSRange) { if !raw && r.length > 0 { storage.addAttribute(.foregroundColor, value: NSColor.clear, range: abs(r)) } }

            // Bloques de código ```
            if line.hasPrefix("```") {
                inFence.toggle()
                storage.addAttributes([.font: mono, .foregroundColor: marker], range: lineRange)
                continue
            }
            if inFence {
                storage.addAttributes([.font: mono, .backgroundColor: codeBG], range: lineRange)
                continue
            }

            let para = NSMutableParagraphStyle()
            para.setParagraphStyle(paragraph)

            if let m = heading.firstMatch(in: line, range: local) {
                let level = m.range(at: 1).length
                let sizes: [CGFloat] = [26, 21, 18, 16, 15, 15]
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: sizes[level - 1], weight: level == 1 ? .bold : .semibold), range: lineRange)
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range(at: 1)))
                hide(NSRange(location: 0, length: m.range.length))
                para.paragraphSpacingBefore = level == 1 ? 14 : 10
                para.paragraphSpacing = 4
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
                if !raw {
                    hide(NSRange(location: m.range(at: 1).length, length: boxRange.location - m.range(at: 1).length))
                    clear(boxRange)
                    result.decor.boxes.append((abs(boxRange), checked))
                }
                indent(para, line, m.range.length)
            } else if let m = bullet.firstMatch(in: line, range: local) ?? number.firstMatch(in: line, range: local) {
                storage.addAttributes([.foregroundColor: Theme.greenNS, .font: NSFont.systemFont(ofSize: MarkdownTextView.bodySize, weight: .bold)], range: abs(m.range(at: 2)))
                let marker2 = (line as NSString).substring(with: m.range(at: 2))
                if !raw && ["-", "*", "+"].contains(marker2) {
                    clear(m.range(at: 2))
                    result.decor.bullets.append(abs(m.range(at: 2)))
                }
                indent(para, line, m.range.length)
            } else if let m = quote.firstMatch(in: line, range: local) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
                storage.addAttribute(.foregroundColor, value: Theme.yellowNS, range: abs(m.range(at: 1)))
                if !raw { clear(m.range(at: 1)); result.decor.quotes.append(lineRange) }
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
                    let w = min(img.size.width, maxImageWidth)
                    let h = min(w * img.size.height / img.size.width, 460)
                    let size = CGSize(width: h < w * img.size.height / img.size.width ? h * img.size.width / img.size.height : w, height: h)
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
                hide(NSRange(location: m.range.location, length: 1))
                hide(NSRange(location: NSMaxRange(m.range) - 1, length: 1))
            }
            for m in bold.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask), range: sub) }
                }
                let ml = m.range(at: 1).length
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: ml)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - ml, length: ml)))
                hide(NSRange(location: m.range.location, length: ml))
                hide(NSRange(location: NSMaxRange(m.range) - ml, length: ml))
            }
            for m in italic.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask), range: sub) }
                }
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
                hide(NSRange(location: m.range.location, length: 1))
                hide(NSRange(location: NSMaxRange(m.range) - 1, length: 1))
            }
            for m in strike.matches(in: line, range: local) {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: abs(m.range))
                hide(NSRange(location: m.range.location, length: 2))
                hide(NSRange(location: NSMaxRange(m.range) - 2, length: 2))
            }
            for m in link.matches(in: line, range: local) {
                let target = (line as NSString).substring(with: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range))
                if let url = URL(string: target), url.scheme != nil {
                    storage.addAttribute(.link, value: url, range: abs(m.range(at: 1)))
                } else {
                    storage.addAttribute(.foregroundColor, value: Theme.greenNS, range: abs(m.range(at: 1)))
                }
                hide(NSRange(location: m.range.location, length: 1))
                hide(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))))
            }
        }
        storage.endEditing()
        return result
    }

    private static func indent(_ para: NSMutableParagraphStyle, _ line: String, _ prefixLength: Int) {
        let prefix = String(line.prefix(prefixLength))
        let width = (prefix as NSString).size(withAttributes: [.font: bodyFont]).width
        para.headIndent = width
        para.paragraphSpacing = 2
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
