import SwiftUI
import AppKit

// MARK: - Bloque de código (como el de Notion: caja propia, con su lenguaje)

struct CodeBlock: View {
    let lang: String
    let text: String
    let editable: Bool
    let onChange: (String, String) -> Void
    @State private var hover = false
    @State private var copied = false

    static let languages = ["Automático", "Texto", "Bash", "C", "C++", "C#", "CSS", "Go", "HTML", "Java", "JavaScript", "JSON", "Kotlin",
                            "Lua", "Markdown", "Nuke", "PHP", "Python", "Ruby", "Rust", "SQL", "Swift", "TypeScript", "XML", "YAML"]

    /// El nombre que se enseña para lo que haya escrito tras las comillas («swift» → «Swift»).
    private var shown: String {
        let clean = lang.trimmingCharacters(in: .whitespaces)
        // Sin lenguaje puesto se adivina; si no está claro, queda como texto.
        if clean.isEmpty { return CodeHighlighter.detectedName(text).map { "Auto · " + $0 } ?? "Automático" }
        if clean.lowercased() == "texto" { return "Texto" }
        return Self.languages.first { $0.lowercased() == clean.lowercased() } ?? clean
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(Self.languages, id: \.self) { name in
                        Button(name) { onChange(name == "Automático" ? "" : name.lowercased(), text) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(shown)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(!editable)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }
                .buttonStyle(.borderless)
                .opacity(hover || copied ? 1 : 0)
            }
            .padding(.horizontal, 12).padding(.top, 8)
            CodeEditor(text: text, lang: lang, editable: editable) { onChange(lang, $0) }
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.09)))
        .onHover { hover = $0 }
    }
}

/// El texto del código: letra de ancho fijo, sin formato, y tan alto como lo que tiene dentro.
struct CodeEditor: NSViewRepresentable {
    let text: String
    let lang: String
    let editable: Bool
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CodeTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let tv = CodeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 40), textContainer: container)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = .zero
        tv.font = CodeTextView.codeFont
        tv.textColor = .labelColor
        tv.insertionPointColor = Theme.greenNS
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.typingAttributes = [.font: CodeTextView.codeFont, .foregroundColor: NSColor.labelColor]
        tv.delegate = context.coordinator
        tv.string = text
        tv.isEditable = editable
        tv.lang = lang
        tv.highlight()
        return tv
    }

    func updateNSView(_ tv: CodeTextView, context: Context) {
        context.coordinator.parent = self
        if tv.isEditable != editable { tv.isEditable = editable }
        // Solo se pisa el texto si viene de fuera (no mientras se escribe aquí).
        var changed = false
        if tv.string != text, tv.window?.firstResponder !== tv { tv.string = text; changed = true }
        if tv.lang != lang { tv.lang = lang; changed = true }
        if changed { tv.highlight() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: CodeTextView, context: Context) -> CGSize? {
        // Cuando preguntan sin un ancho de verdad, se responde con el último ancho conocido: así el texto no se
        // vuelve a componer entero a otro ancho solo para contestar.
        let fallback = tv.lastWidth ?? (tv.bounds.width > 80 ? tv.bounds.width : 600)
        let width = (proposal.width ?? 0) >= 80 && (proposal.width ?? 0) < 20000 ? (proposal.width ?? fallback) : fallback
        return CGSize(width: width, height: tv.height(forWidth: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? CodeTextView else { return }
            tv.invalidateIntrinsicContentSize()
            tv.highlight()
            parent.onChange(tv.string)
        }
    }
}

final class CodeTextView: NSTextView {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    /// El lenguaje del bloque (vacío: se adivina).
    var lang = ""

    /// Vuelve a pintar el código con los colores de su lenguaje.
    func highlight() {
        // Mientras se compone un carácter (acentos, emojis) no se toca el texto.
        guard let storage = textStorage, !hasMarkedText() else { return }
        CodeHighlighter.apply(to: storage, lang: lang)
        typingAttributes = [.font: CodeTextView.codeFont, .foregroundColor: NSColor.labelColor]
    }

    /// El último ancho al que se midió de verdad.
    private(set) var lastWidth: CGFloat?
    /// Altos ya calculados, por ancho. Componer un bloque largo es caro y SwiftUI pregunta muchas veces seguidas.
    private var heights: [Int: CGFloat] = [:]

    override func didChangeText() {
        heights.removeAll()
        super.didChangeText()
    }

    override var string: String {
        get { super.string }
        set { heights.removeAll(); super.string = newValue }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 20 }
        let key = Int(width.rounded())
        if let known = heights[key] { return known }
        if abs(tc.size.width - width) > 0.5 { tc.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height + lm.extraLineFragmentRect.height
        let result = max(18, ceil(used))
        heights[key] = result
        lastWidth = width
        return result
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 80 ? bounds.width : 600))
    }

    // El tabulador mete cuatro espacios, como en cualquier editor de código.
    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }

    // La rueda mueve la página, no este trozo.
    override func scrollWheel(with event: NSEvent) {
        if let sv = enclosingScrollView { sv.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
