import SwiftUI
import AppKit

// MARK: - Tabla simple (como la /tabla de Notion)

private struct PageColumnKey: EnvironmentKey { static let defaultValue: CGFloat = 740 }
extension EnvironmentValues {
    var pageColumn: CGFloat {
        get { self[PageColumnKey.self] }
        set { self[PageColumnKey.self] = newValue }
    }
}

struct SimpleTable: View {
    let rows: [[String]]
    let onChange: ([[String]]) -> Void
    let onRemove: () -> Void
    @State private var confirmRemove = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.blockDrag) private var drag
    @Environment(\.blockDragId) private var dragId

    static let colors = ["gray", "brown", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "red"]
    /// Los colores que se ofrecen en los menús, con su nombre.
    static let palette: [(String, String)] = [("gray", "Gris"), ("brown", "Marrón"), ("orange", "Naranja"), ("yellow", "Amarillo"),
                                              ("green", "Verde"), ("blue", "Azul"), ("purple", "Morado"), ("pink", "Rosa"), ("red", "Rojo")]

    private static let widthMark = try! NSRegularExpression(pattern: #"^\{w:(\d{2,4})\} ?"#)

    /// El ancho fijado para una columna: lo lleva la celda de la primera fila, «{w:140} Nombre».
    static func width(of cell: String) -> CGFloat? {
        guard let m = widthMark.firstMatch(in: cell, range: NSRange(location: 0, length: (cell as NSString).length)) else { return nil }
        return Double((cell as NSString).substring(with: m.range(at: 1))).map { CGFloat($0) }
    }

    /// Los anchos de columna los lleva la primera fila. Si las filas cambian de sitio, se quedan arriba,
    /// en la fila que ahora sea la primera, y no se van con la que se movió.
    static func carryWidths(from old: [[String]], to new: [[String]]) -> [[String]] {
        guard let head = old.first, !new.isEmpty else { return new }
        let widths = head.map { width(of: $0) }
        guard widths.contains(where: { $0 != nil }) else { return new }
        var out = new.map { $0.map(withoutWidth) }
        for c in 0..<min(widths.count, out[0].count) {
            if let w = widths[c] { out[0][c] = "{w:\(Int(w))} " + out[0][c] }
        }
        return out
    }

    static func withoutWidth(_ cell: String) -> String {
        widthMark.stringByReplacingMatches(in: cell, range: NSRange(location: 0, length: (cell as NSString).length), withTemplate: "")
    }

    private static let heightMark = try! NSRegularExpression(pattern: #"^\{h:(\d{2,4})\} ?"#)

    /// El alto fijado para una fila: lo lleva su primera celda, «{h:220} texto». Viaja con la fila si se mueve.
    static func height(of cell: String) -> CGFloat? {
        let cell = withoutWidth(cell)
        guard let m = heightMark.firstMatch(in: cell, range: NSRange(location: 0, length: (cell as NSString).length)) else { return nil }
        return Double((cell as NSString).substring(with: m.range(at: 1))).map { CGFloat($0) }
    }

    static func withoutHeight(_ cell: String) -> String {
        heightMark.stringByReplacingMatches(in: cell, range: NSRange(location: 0, length: (cell as NSString).length), withTemplate: "")
    }

    /// La misma celda con otro alto de fila (o sin ninguno), sin tocar su ancho, su color ni su texto.
    static func settingHeight(_ cell: String, _ height: Int?) -> String {
        let w = width(of: cell).map { "{w:\(Int($0))} " } ?? ""
        let h = height.map { "{h:\($0)} " } ?? ""
        return w + h + withoutHeight(withoutWidth(cell))
    }

    /// Recompone una celda con otro color o texto, conservando el ancho de columna que llevara.
    /// Los días de una «semana en blanco», de lunes a domingo.
    static let weekdays = ["Lunes", "Martes", "Miércoles", "Jueves", "Viernes", "Sábado", "Domingo"]

    /// Una tabla cuya cabecera son justo los siete días es un calendario en blanco: sus casillas son altas, como
    /// las de un calendario de pared, para escribir dentro. No hace falta ninguna marca: basta con esa cabecera.
    static func isWeek(_ rows: [[String]]) -> Bool {
        guard let head = rows.first, head.count == 7 else { return false }
        let names = head.map { split($0).text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces).lowercased() }
        return names == weekdays.map { $0.lowercased() }
    }

    static func compose(from old: String, color: String?, text: String) -> String {
        let mark = (width(of: old).map { "{w:\(Int($0))} " } ?? "") + (height(of: old).map { "{h:\(Int($0))} " } ?? "")
        return mark + (color.map { "{\($0)} " } ?? "") + text
    }

    /// Una celda puede empezar por «{color}» para llevar color de fondo: "{blue} texto".
    static func split(_ raw: String) -> (color: String?, text: String) {
        let cell = withoutHeight(withoutWidth(raw))
        guard cell.hasPrefix("{"), let end = cell.firstIndex(of: "}") else { return (nil, cell) }
        var name = String(cell[cell.index(after: cell.startIndex)..<end])
        // También como lo escribe Notion (y los agentes que copian de allí): «{color:gray_bg}», «{blue_background}».
        if name.hasPrefix("color:") { name.removeFirst(6) }
        for tail in ["_background", "_bg"] where name.hasSuffix(tail) { name.removeLast(tail.count) }
        guard colors.contains(name) else { return (nil, cell) }
        return (name, String(cell[cell.index(after: end)...]).trimmingCharacters(in: .whitespaces))
    }

    static func tint(_ name: String) -> Color {
        switch name {
        case "gray": return .gray
        case "brown": return .brown
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "teal": return .green   // Notion llama «teal» a su verde
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        default: return .red
        }
    }

    var body: some View {
        TableGrid(rows: rows, editable: enabled, onChange: onChange, onRemove: { confirmRemove = true },
                  onBlockDrag: { point in if let dragId { drag?.moved?(dragId, point) } },
                  onBlockDrop: { if let dragId { drag?.ended(dragId) } })
            .confirmationDialog("¿Quitar esta tabla de la página?", isPresented: $confirmRemove) {
                Button("Quitar tabla", role: .destructive) { onRemove() }
            } message: {
                Text("La versión anterior queda en el historial de la página.")
            }
    }
}

/// La tabla se dibuja de una pieza (no una vista por celda): así una tabla de cientos de celdas no frena la página.
struct TableGrid: NSViewRepresentable {
    let rows: [[String]]
    let editable: Bool
    let onChange: ([[String]]) -> Void
    let onRemove: () -> Void
    var onBlockDrag: ((CGPoint) -> Void)? = nil
    var onBlockDrop: (() -> Void)? = nil

    func makeNSView(context: Context) -> PassScrollView {
        let sv = PassScrollView()
        sv.hasHorizontalScroller = true
        sv.hasVerticalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.drawsBackground = false
        sv.verticalScrollElasticity = .none
        let grid = TableGridView()
        sv.documentView = grid
        apply(grid)
        return sv
    }

    func updateNSView(_ sv: PassScrollView, context: Context) {
        if let grid = sv.documentView as? TableGridView { apply(grid) }
    }

    private func apply(_ grid: TableGridView) {
        grid.onChange = onChange
        grid.onRemove = onRemove
        grid.onBlockDrag = onBlockDrag
        grid.onBlockDrop = onBlockDrop
        grid.editable = editable
        if grid.rows != rows { grid.adopt(rows) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView sv: PassScrollView, context: Context) -> CGSize? {
        guard let grid = sv.documentView as? TableGridView else { return nil }
        let size = grid.contentSize
        guard let proposed = proposal.width, proposed.isFinite else { return CGSize(width: size.width, height: size.height) }
        // Cuando SwiftUI tantea con anchos mínimos, la tabla dice que puede encoger (tiene desplazamiento propio).
        let available = max(proposed, min(size.width, 160))
        // Si no cabe a lo ancho, se deja sitio a la barra de desplazamiento.
        return size.width > available ? CGSize(width: available, height: size.height + 14) : CGSize(width: size.width, height: size.height)
    }
}

private final class ClosureItem: NSMenuItem {
    private var handler: (() -> Void)?
    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        self.handler = handler
        target = self
    }
    @objc private func run() { handler?() }
}

/// Las marcas de formato de una celda, guardadas en el propio texto mientras se edita: así se escribe viendo
/// la negrita como negrita (y no entre asteriscos), y al terminar se vuelve a escribir en Markdown.
private extension NSAttributedString.Key {
    static let cellBold = NSAttributedString.Key("alvidinote.celda.negrita")
    static let cellItalic = NSAttributedString.Key("alvidinote.celda.cursiva")
    static let cellLink = NSAttributedString.Key("alvidinote.celda.enlace")
    static let cellInk = NSAttributedString.Key("alvidinote.celda.tinta")
    static let cellWash = NSAttributedString.Key("alvidinote.celda.fondo")
}

/// El texto de la celda que se está escribiendo. Lo que se pega entra sin formato ajeno.
private final class CellTextView: NSTextView {
    /// Cómo es el texto normal de esta celda, sin negrita, cursiva, enlace ni color.
    var plainAttributes: [NSAttributedString.Key: Any] = [:]
    /// Lo pegado entra como texto normal: no hereda la negrita ni el color de la palabra que tenga al lado.
    override func paste(_ sender: Any?) {
        if !plainAttributes.isEmpty { typingAttributes = plainAttributes }
        pasteAsPlainText(sender)
    }
    /// Cada celda lleva la cuenta de sus propios cambios mientras se escribe en ella: así ⌘Z deshace lo último
    /// que se ha hecho en la celda (una negrita, unas letras) sin mezclarse con el resto de la página.
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
}

final class TableGridView: NSView, NSTextViewDelegate {
    var rows: [[String]] = [] { didSet { relayout() } }
    var onChange: (([[String]]) -> Void)?
    var onRemove: (() -> Void)?
    /// Un calendario en blanco se coge de sus días para moverlo entero por la página.
    var onBlockDrag: ((CGPoint) -> Void)?
    var onBlockDrop: (() -> Void)?
    var editable = true
    private var overDays = false { didSet { if overDays != oldValue { (overDays ? NSCursor.openHand : NSCursor.arrow).set() } } }

    private var texts: [[NSAttributedString]] = []
    private var tints: [[String?]] = []
    private var colX: [CGFloat] = [0]
    private var rowY: [CGFloat] = [0]
    private var cellText: CellTextView?
    /// Lo que decía la celda al empezar a escribir en ella, para saber si ha cambiado.
    private var editOriginal = ""
    /// La columna sobre cuyo borde derecho está el puntero (para ensancharla o estrecharla).
    private var edgeHot: Int? { didSet { if edgeHot != oldValue { (edgeHot == nil ? NSCursor.arrow : NSCursor.resizeLeftRight).set() } } }
    private var editing: (r: Int, c: Int)?
    /// Varias celdas cogidas a la vez (arrastrando de una a otra, o con ⇧+clic): de esquina a esquina.
    private var picked: (r0: Int, c0: Int, r1: Int, c1: Int)? { didSet { needsDisplay = true } }
    private var pickedRows: ClosedRange<Int>? { picked.map { min($0.r0, $0.r1)...max($0.r0, $0.r1) } }
    private var pickedCols: ClosedRange<Int>? { picked.map { min($0.c0, $0.c1)...max($0.c0, $0.c1) } }
    private func isPicked(_ r: Int, _ c: Int) -> Bool { (pickedRows?.contains(r) ?? false) && (pickedCols?.contains(c) ?? false) }
    /// Un calendario en blanco (cabecera de lunes a domingo): los días no se tocan y las casillas se estiran hacia abajo.
    private var week = false
    /// La fila sobre cuyo borde de abajo está el puntero (para estirarla), en un calendario en blanco.
    private var edgeRowHot: Int? { didSet { if edgeRowHot != oldValue { (edgeRowHot == nil ? NSCursor.arrow : NSCursor.resizeUpDown).set() } } }
    static let weekRow: CGFloat = 170

    private static let padX: CGFloat = 10
    private static let padY: CGFloat = 9
    private static let fontSize: CGFloat = 14
    /// Renglones holgados dentro de la celda, como en Notion: un texto largo en una columna estrecha se lee bien.
    private static let cellParagraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4.5
        return p
    }()

    /// Margen a la izquierda y arriba para las asas de fila y de columna; a la derecha y abajo, para las barras «+».
    static let marginX: CGFloat = 22
    private static let marginY: CGFloat = 20
    private static let bar: CGFloat = 18
    /// Dónde queda la rejilla dentro de la vista: así, al elegir la tabla junto a otros bloques, se marca la rejilla.
    static var gridMargin: EdgeInsets { EdgeInsets(top: marginY, leading: marginX, bottom: 1 + bar + 4, trailing: 0) }
    /// En un calendario en blanco, a la izquierda va una franja con «Semana 1», «Semana 2»…
    static let weekLabel: CGFloat = 84
    private var ox: CGFloat { Self.marginX + (week ? Self.weekLabel : 0) }
    private var oy: CGFloat { Self.marginY }
    private var gridWidth: CGFloat { colX.last ?? 0 }
    private var gridHeight: CGFloat { rowY.last ?? 0 }
    private var hover: (r: Int, c: Int)? { didSet { if hover?.r != oldValue?.r || hover?.c != oldValue?.c { needsDisplay = true } } }
    private var inside = false { didSet { if inside != oldValue { needsDisplay = true } } }
    /// Fila o columna que se está arrastrando, y la línea donde caería.
    private var dragBand: (isRow: Bool, index: Int)?
    private var dropLine: Int?
    /// Por dónde va el puntero mientras se arrastra, y a qué distancia del principio de la fila o columna se cogió.
    private var dragAt: CGFloat = 0
    private var dragGrab: CGFloat = 0
    /// El asa sobre la que está el puntero (para resaltarla): fila, columna o ninguna.
    private var hotHandle: Bool? { didSet { if hotHandle != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    var contentSize: NSSize { NSSize(width: ox + gridWidth + 1 + Self.bar + 4, height: oy + gridHeight + 1 + Self.bar + 4) }

    private static func baseAttributes(header: Bool) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: header ? .medium : .regular), .foregroundColor: NSColor.labelColor, .paragraphStyle: cellParagraph]
    }

    /// Texto de una celda con su formato: negrita, cursiva, color y enlaces ya sin los símbolos de Markdown.
    /// Cada formato deja además su marca, para poder devolverlo a Markdown después de editarlo.
    private static func attributed(_ text: String, header: Bool) -> NSAttributedString {
        // «<br>» es un salto de línea dentro de la celda (en Markdown una fila de tabla no puede partirse).
        let broken = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        let out = NSMutableAttributedString(string: broken, attributes: baseAttributes(header: header))
        func strip(_ rx: NSRegularExpression, group: Int, trait: NSFontTraitMask, mark: NSAttributedString.Key) {
            for m in rx.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
                let inner = NSMutableAttributedString(attributedString: out.attributedSubstring(from: m.range(at: group)))
                let whole = NSRange(location: 0, length: inner.length)
                inner.enumerateAttribute(.font, in: whole) { value, range, _ in
                    if let f = value as? NSFont { inner.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: trait), range: range) }
                }
                inner.addAttribute(mark, value: true, range: whole)
                out.replaceCharacters(in: m.range, with: inner)
            }
        }
        // Texto con color («{{blue|texto}}»), como los resaltados de Notion.
        for m in MarkdownStyler.inlineColor.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
            let name = (out.string as NSString).substring(with: m.range(at: 1))
            let inner = NSMutableAttributedString(attributedString: out.attributedSubstring(from: m.range(at: 3)))
            let whole = NSRange(location: 0, length: inner.length)
            if m.range(at: 2).location != NSNotFound {
                inner.addAttribute(.backgroundColor, value: MarkdownStyler.washColor(name), range: whole)
                inner.addAttribute(.cellWash, value: name, range: whole)
            } else {
                inner.addAttribute(.foregroundColor, value: MarkdownStyler.inkColor(name), range: whole)
                inner.addAttribute(.cellInk, value: name, range: whole)
            }
            out.replaceCharacters(in: m.range, with: inner)
        }
        for m in MarkdownStyler.link.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
            let inner = NSMutableAttributedString(attributedString: out.attributedSubstring(from: m.range(at: 1)))
            inner.addAttribute(.cellLink, value: (out.string as NSString).substring(with: m.range(at: 2)), range: NSRange(location: 0, length: inner.length))
            out.replaceCharacters(in: m.range, with: inner)
        }
        strip(MarkdownStyler.bold, group: 2, trait: .boldFontMask, mark: .cellBold)
        strip(MarkdownStyler.italic, group: 2, trait: .italicFontMask, mark: .cellItalic)
        return out
    }

    /// El camino de vuelta: del texto con formato que se ha editado, a Markdown.
    private static func markdown(from text: NSAttributedString) -> String {
        struct Style: Equatable { var bold = false, italic = false; var link: String?, ink: String?, wash: String? }
        var runs: [(style: Style, text: String)] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
            let style = Style(bold: attrs[.cellBold] != nil, italic: attrs[.cellItalic] != nil, link: attrs[.cellLink] as? String,
                              ink: attrs[.cellInk] as? String, wash: attrs[.cellWash] as? String)
            let piece = (text.string as NSString).substring(with: range).replacingOccurrences(of: "\u{2028}", with: "\n")
            // Los trozos seguidos con el mismo formato son uno solo, aunque el sistema los haya partido.
            if let last = runs.last, last.style == style { runs[runs.count - 1].text += piece } else { runs.append((style, piece)) }
        }
        var out = ""
        for run in runs {
            let core = run.text.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty, run.style != Style() else { out += run.text; continue }
            // Los espacios de los bordes van fuera de los símbolos: «**hola **» no sería negrita.
            let lead = String(run.text.prefix(while: { $0 == " " }))
            let trail = String(run.text.reversed().prefix(while: { $0 == " " }))
            var piece = core
            if run.style.italic { piece = "*" + piece + "*" }
            if run.style.bold { piece = "**" + piece + "**" }
            if let link = run.style.link { piece = "[" + piece + "](" + link + ")" }
            if let ink = run.style.ink { piece = "{{" + ink + "|" + piece + "}}" }
            else if let wash = run.style.wash { piece = "{{" + wash + "_bg|" + piece + "}}" }
            out += lead + piece + trail
        }
        // Los saltos de línea de la celda se guardan como «<br>».
        return out.replacingOccurrences(of: "\n", with: "<br>")
    }

    private func relayout() {
        let cols = rows.map(\.count).max() ?? 0
        texts = []
        tints = []
        for (r, row) in rows.enumerated() {
            var line: [NSAttributedString] = [], colors: [String?] = []
            for c in 0..<cols {
                let parts = SimpleTable.split(c < row.count ? row[c] : "")
                line.append(Self.attributed(parts.text, header: r == 0))
                colors.append(parts.color)
            }
            texts.append(line)
            tints.append(colors)
        }
        // Ancho de cada columna según su contenido, entre un mínimo y un máximo; lo largo salta de línea.
        var widths = [CGFloat](repeating: 80, count: cols)
        for line in texts {
            for (c, t) in line.enumerated() { widths[c] = max(widths[c], min(380, ceil(t.size().width) + Self.padX * 2 + 2)) }
        }
        // Una columna con el ancho fijado (las tablas traídas de Notion) lo respeta; lo largo salta de línea.
        if let head = rows.first {
            for c in 0..<min(cols, head.count) { if let fixed = SimpleTable.width(of: head[c]) { widths[c] = max(48, min(900, fixed)) } }
        }
        colX = [0]
        for w in widths { colX.append(colX[colX.count - 1] + w) }
        rowY = [0]
        week = SimpleTable.isWeek(rows)
        for (r, line) in texts.enumerated() {
            // En un calendario en blanco las casillas de los días son altas aunque estén vacías, y se pueden estirar.
            var h: CGFloat = 37
            if r > 0 {
                let fixed: CGFloat? = rows[r].first.flatMap { SimpleTable.height(of: $0) }
                if let fixed { h = max(37, min(2000, fixed)) } else if week { h = Self.weekRow }
            }
            for (c, t) in line.enumerated() where t.length > 0 {
                let box = t.boundingRect(with: NSSize(width: widths[c] - Self.padX * 2, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
                h = max(h, ceil(box.height) + Self.padY * 2)
            }
            rowY.append(rowY[rowY.count - 1] + h)
        }
        setFrameSize(contentSize)
        if let e = editing {
            if e.r < texts.count, e.c < cols { cellText?.frame = editorFrame(e.r, e.c) } else { cancelEdit() }
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { contentSize }

    private func cellRect(_ r: Int, _ c: Int) -> NSRect {
        NSRect(x: ox + colX[c], y: oy + rowY[r], width: colX[c + 1] - colX[c], height: rowY[r + 1] - rowY[r])
    }

    private func cell(at p: NSPoint) -> (r: Int, c: Int)? {
        let p = NSPoint(x: p.x - ox, y: p.y - oy)
        guard let r = rowY.dropFirst().firstIndex(where: { p.y < $0 }), let c = colX.dropFirst().firstIndex(where: { p.x < $0 }),
              p.x >= 0, p.y >= 0 else { return nil }
        return (r - 1, c - 1)
    }

    override func draw(_ dirty: NSRect) {
        guard let width = colX.last, let height = rowY.last, !texts.isEmpty else { return }
        for r in 0..<texts.count {
            if oy + rowY[r + 1] < dirty.minY || oy + rowY[r] > dirty.maxY { continue }
            for c in 0..<texts[r].count {
                if ox + colX[c + 1] < dirty.minX || ox + colX[c] > dirty.maxX { continue }
                let rect = cellRect(r, c)
                if let name = tints[r][c] {
                    NSColor(SimpleTable.tint(name)).withAlphaComponent(0.24).setFill()
                    rect.fill(using: .sourceOver)
                } else if r == 0 {
                    NSColor.labelColor.withAlphaComponent(week ? 0.075 : 0.045).setFill()
                    rect.fill(using: .sourceOver)
                } else if week, c >= 5 {
                    // El fin de semana, un punto más oscuro, como en un calendario de pared.
                    NSColor.labelColor.withAlphaComponent(0.025).setFill()
                    rect.fill(using: .sourceOver)
                }
                if let e = editing, e.r == r, e.c == c { continue }
                if week, r == 0 {
                    // Los días, centrados en su columna.
                    // Los días, centrados en su columna y en el verde de AlvidiNote.
                    let day = NSMutableAttributedString(attributedString: texts[r][c])
                    day.addAttribute(.foregroundColor, value: Theme.greenNS, range: NSRange(location: 0, length: day.length))
                    let size = day.size()
                    let x: CGFloat = max(rect.minX + 4, rect.midX - size.width / 2)
                    day.draw(at: NSPoint(x: x, y: rect.midY - size.height / 2))
                    continue
                }
                texts[r][c].draw(with: rect.insetBy(dx: Self.padX, dy: Self.padY), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        for x in colX { NSRect(x: ox + x, y: oy, width: 1, height: height).fill(using: .sourceOver) }
        for y in rowY { NSRect(x: ox, y: oy + y, width: width + 1, height: 1).fill(using: .sourceOver) }
        if let rs = pickedRows, let cs = pickedCols, rs.upperBound + 1 < rowY.count, cs.upperBound + 1 < colX.count {
            // Las celdas cogidas: un velo verde y su borde, como en Notion.
            let box = NSRect(x: ox + colX[cs.lowerBound], y: oy + rowY[rs.lowerBound],
                             width: colX[cs.upperBound + 1] - colX[cs.lowerBound] + 1, height: rowY[rs.upperBound + 1] - rowY[rs.lowerBound] + 1)
            Theme.greenNS.withAlphaComponent(0.16).setFill()
            box.fill(using: .sourceOver)
            Theme.greenNS.setStroke()
            let edge = NSBezierPath(rect: box.insetBy(dx: 0.75, dy: 0.75))
            edge.lineWidth = 1.5
            edge.stroke()
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
        }
        if week, rowY.count > 2 {
            // La franja de la izquierda: «Semana 1», «Semana 2»… El número es el de la fila, así que se recoloca solo.
            let left: CGFloat = Self.marginX
            let top: CGFloat = oy + rowY[1]
            for y in rowY.dropFirst() { NSRect(x: left, y: oy + y, width: Self.weekLabel, height: 1).fill(using: .sourceOver) }
            NSRect(x: left, y: top, width: 1, height: height - rowY[1]).fill(using: .sourceOver)
            let font = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12.5), toHaveTrait: .boldFontMask)
            for r in 1..<(rowY.count - 1) {
                let band = NSRect(x: left + 1, y: oy + rowY[r] + 1, width: Self.weekLabel - 1, height: rowY[r + 1] - rowY[r] - 1)
                NSColor.labelColor.withAlphaComponent(0.075).setFill()
                band.fill(using: .sourceOver)
                let label = NSAttributedString(string: "Semana \(r)", attributes: [.font: font, .foregroundColor: Theme.greenNS])
                let size = label.size()
                label.draw(at: NSPoint(x: band.midX - size.width / 2, y: band.minY + Self.padY))
            }
            NSColor.labelColor.withAlphaComponent(0.13).setFill()
        }
        guard editable, inside else { return }
        // Barras «+»: a la derecha añade una columna; abajo, una fila.
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        let right = rightBar, bottom = bottomBar
        // Un calendario en blanco tiene siempre sus siete días: no se le añaden columnas.
        let bars: [NSRect] = week ? [bottom] : [right, bottom]
        for box in bars { NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill() }
        NSColor.secondaryLabelColor.setStroke()
        for box in bars {
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: box.midX - 4, y: box.midY)); plus.line(to: NSPoint(x: box.midX + 4, y: box.midY))
            plus.move(to: NSPoint(x: box.midX, y: box.midY - 4)); plus.line(to: NSPoint(x: box.midX, y: box.midY + 4))
            plus.lineWidth = 1.4
            plus.stroke()
        }
        // Fila o columna que se está moviendo: queda atenuada en su sitio, una copia sigue al puntero
        // y una línea marca dónde caerá (como en Notion).
        if let band = dragBand {
            let rect = band.isRow ? NSRect(x: ox, y: oy + rowY[band.index], width: width, height: rowY[band.index + 1] - rowY[band.index])
                                  : NSRect(x: ox + colX[band.index], y: oy, width: colX[band.index + 1] - colX[band.index], height: height)
            NSColor.windowBackgroundColor.withAlphaComponent(0.55).setFill()
            rect.fill(using: .sourceOver)
            if let line = dropLine {
                Theme.greenNS.setFill()
                if band.isRow, line < rowY.count { NSRect(x: ox, y: oy + rowY[line] - 1, width: width, height: 3).fill() }
                if !band.isRow, line < colX.count { NSRect(x: ox + colX[line] - 1, y: oy, width: 3, height: height).fill() }
            }
            var ghost = rect
            if band.isRow { ghost.origin.y = min(max(oy - 6, dragAt - dragGrab), oy + height - rect.height + 6) }
            else { ghost.origin.x = min(max(ox - 6, dragAt - dragGrab), ox + width - rect.width + 6) }
            let shape = NSBezierPath(roundedRect: ghost, xRadius: 5, yRadius: 5)
            Theme.greenNS.withAlphaComponent(0.2).setFill()
            shape.fill()
            Theme.greenNS.withAlphaComponent(0.9).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }
        // Asas de la fila y la columna bajo el ratón: clic para el menú, arrastrar para mover.
        if let h = hover, h.r < rowY.count - 1, h.c < colX.count - 1 {
            if !(week && h.r == 0) { drawHandle(rowHandle(h.r), vertical: true, hot: hotHandle == true || dragBand?.isRow == true) }
            if !week { drawHandle(columnHandle(h.c), vertical: false, hot: hotHandle == false || dragBand?.isRow == false) }
        }
    }

    /// Un asa con sus seis puntitos, como las de Notion.
    private func drawHandle(_ rect: NSRect, vertical: Bool, hot: Bool) {
        NSColor.labelColor.withAlphaComponent(hot ? 0.3 : 0.14).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        NSColor.labelColor.withAlphaComponent(hot ? 0.9 : 0.55).setFill()
        for i in 0..<3 {
            for j in 0..<2 {
                let a = CGFloat(i - 1) * 5, b = CGFloat(j) * 4 - 2
                let center = vertical ? NSPoint(x: rect.midX + b, y: rect.midY + a) : NSPoint(x: rect.midX + a, y: rect.midY + b)
                NSBezierPath(ovalIn: NSRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2)).fill()
            }
        }
    }

    private var rightBar: NSRect { NSRect(x: ox + gridWidth + 4, y: oy, width: Self.bar - 2, height: gridHeight) }
    private var bottomBar: NSRect { NSRect(x: ox, y: oy + gridHeight + 4, width: gridWidth, height: Self.bar - 2) }
    private func rowHandle(_ r: Int) -> NSRect {
        NSRect(x: Self.marginX - 17, y: oy + (rowY[r] + rowY[r + 1]) / 2 - 13, width: 13, height: 26)
    }
    private func columnHandle(_ c: Int) -> NSRect {
        NSRect(x: ox + (colX[c] + colX[c + 1]) / 2 - 13, y: oy - 17, width: 26, height: 13)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// La fila y la columna que corresponden a un punto, también en los márgenes (para las asas).
    private func band(at p: NSPoint) -> (r: Int?, c: Int?) {
        let r = rowY.dropFirst().firstIndex(where: { p.y - oy < $0 }).map { $0 - 1 }
        let c = colX.dropFirst().firstIndex(where: { p.x - ox < $0 }).map { $0 - 1 }
        return (p.y >= oy ? r : nil, p.x >= ox ? c : nil)
    }

    /// La columna cuyo borde derecho está bajo el puntero, con un margen cómodo para acertar.
    private func edgeColumn(at p: NSPoint) -> Int? {
        guard editable, p.y >= oy, p.y <= oy + gridHeight else { return nil }
        for c in 1..<colX.count where abs(p.x - (ox + colX[c])) <= 4 { return c - 1 }
        return nil
    }

    /// En un calendario en blanco, la fila cuyo borde de abajo está bajo el puntero: arrastrarlo la estira.
    private func edgeRow(at p: NSPoint) -> Int? {
        guard editable, week, p.x >= Self.marginX, p.x <= ox + gridWidth, rowY.count > 2 else { return nil }
        for r in 2..<rowY.count where abs(p.y - (oy + rowY[r])) <= 4 { return r - 1 }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        inside = bounds.contains(p)
        edgeHot = edgeColumn(at: p)
        edgeRowHot = edgeHot == nil ? edgeRow(at: p) : nil
        overDays = editable && week && edgeHot == nil && onBlockDrag != nil && (cell(at: p)?.r == 0)
        if let hit = cell(at: p) { hover = hit }
        else {
            // En el margen se mantiene la otra coordenada: así se puede llegar al asa sin que desaparezca.
            let b = band(at: p)
            if let old = hover { hover = (b.r ?? old.r, b.c ?? old.c) }
        }
        // Sobre el margen de las asas, el cursor de «coger» y el asa resaltada.
        let headerBottom: CGFloat = oy + (rowY.count > 1 ? rowY[1] : 0)
        let onRow = editable && p.x < ox && p.y >= (week ? headerBottom : oy) && p.y <= oy + gridHeight
        let onColumn = editable && !week && p.y < oy && p.x >= ox && p.x <= ox + gridWidth
        let hot: Bool? = onRow ? true : (onColumn ? false : nil)
        if hot != hotHandle {
            hotHandle = hot
            (hot == nil ? NSCursor.arrow : NSCursor.openHand).set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        inside = false
        hover = nil
        edgeHot = nil
        edgeRowHot = nil
        overDays = false
        if hotHandle != nil { hotHandle = nil; NSCursor.arrow.set() }
    }

    /// Mientras se arrastra una fila hacia un borde de la ventana, la página se desliza sola (y la tabla,
    /// de lado, al arrastrar una columna): así se puede llevar una fila a cualquier punto de una tabla larga.
    private func edgeScroll(isRow: Bool, mouseInWindow: NSPoint) -> Bool {
        var scroll: NSScrollView? = enclosingScrollView
        if isRow {
            // El scroll de dentro es el horizontal de la tabla; el de la página es el siguiente hacia arriba.
            var view = scroll?.superview
            scroll = nil
            while let v = view { if let found = v as? NSScrollView { scroll = found; break }; view = v.superview }
        }
        guard let scroll, let doc = scroll.documentView else { return false }
        let clip = scroll.contentView
        let p = clip.convert(mouseInWindow, from: nil)
        let bounds = clip.bounds
        let zone: CGFloat = 60
        var origin = bounds.origin
        if isRow {
            let toTop = clip.isFlipped ? p.y - bounds.minY : bounds.maxY - p.y
            let toBottom = clip.isFlipped ? bounds.maxY - p.y : p.y - bounds.minY
            var step: CGFloat = 0
            if toBottom < zone { step = min(28, (zone - toBottom) * 0.4 + 2) }
            else if toTop < zone { step = -min(28, (zone - toTop) * 0.4 + 2) }
            guard step != 0 else { return false }
            origin.y += clip.isFlipped ? step : -step
            origin.y = min(max(0, origin.y), max(0, doc.frame.height - bounds.height))
        } else {
            var step: CGFloat = 0
            if bounds.maxX - p.x < zone { step = min(28, (zone - (bounds.maxX - p.x)) * 0.4 + 2) }
            else if p.x - bounds.minX < zone { step = -min(28, (zone - (p.x - bounds.minX)) * 0.4 + 2) }
            guard step != 0 else { return false }
            origin.x = min(max(0, origin.x + step), max(0, doc.frame.width - bounds.width))
        }
        guard abs(origin.y - bounds.origin.y) > 0.5 || abs(origin.x - bounds.origin.x) > 0.5 else { return false }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    // MARK: Editar una celda

    /// El mismo hueco exacto en el que se pinta el texto: al entrar en la celda no se mueve ni una letra.
    private func editorFrame(_ r: Int, _ c: Int) -> NSRect {
        cellRect(r, c).insetBy(dx: Self.padX, dy: Self.padY)
    }

    override func mouseDown(with event: NSEvent) {
        guard editable else { return }
        let p = convert(event.locationInWindow, from: nil)
        let anchor: (r: Int, c: Int)? = picked.map { ($0.r0, $0.c0) } ?? editing
        if picked != nil { picked = nil }
        // El borde entre dos columnas: arrastrarlo ensancha o estrecha la de su izquierda.
        if let c = edgeColumn(at: p) { trackWidth(of: c, from: p); return }
        if let r = edgeRow(at: p) { trackHeight(of: r, from: p); return }
        if let hit = cell(at: p) {
            // Los días de un calendario en blanco están fijos: no se escribe encima.
            if week, hit.r == 0 { if cellText != nil { commitEdit() }; trackBlock(from: event); return }
            // ⇧+clic: coge de la celda donde se estaba hasta esta.
            if event.modifierFlags.contains(.shift), let a = anchor, a.r != hit.r || a.c != hit.c {
                if cellText != nil { commitEdit() }
                window?.makeFirstResponder(self)
                picked = (a.r, a.c, hit.r, hit.c)
                return
            }
            // Doble clic (coger una palabra) y ⇧+clic dentro de la celda que se escribe: eso es cosa del texto.
            if let e = editing, e.r == hit.r, e.c == hit.c, let view = cellText, event.clickCount > 1 || event.modifierFlags.contains(.shift) {
                view.mouseDown(with: event)
                return
            }
            trackCells(from: event, at: hit)
            return
        }
        if cellText != nil { commitEdit() }
        let b = band(at: p)
        if !week, rightBar.insetBy(dx: -3, dy: 0).contains(p) { addColumn(); return }
        if bottomBar.insetBy(dx: 0, dy: -3).contains(p) { addRow(); return }
        // Asas: arrastrar mueve la fila o la columna; un clic abre su menú.
        if p.x < ox, let r = b.r, r < rows.count { if !(week && r == 0) { trackHandle(from: p, isRow: true, index: r) } }
        else if !week, p.y < oy, let c = b.c { trackHandle(from: p, isRow: false, index: c) }
    }

    /// La celda bajo el puntero o, si se ha salido de la tabla, la más cercana.
    private func nearestCell(to p: NSPoint) -> (r: Int, c: Int) {
        let x: CGFloat = p.x - ox, y: CGFloat = p.y - oy
        let lastRow = max(0, rowY.count - 2), lastCol = max(0, colX.count - 2)
        var r = rowY.dropFirst().firstIndex(where: { y < $0 }).map { $0 - 1 } ?? lastRow
        let c = colX.dropFirst().firstIndex(where: { x < $0 }).map { $0 - 1 } ?? lastCol
        // Los días de un calendario en blanco no se cogen.
        if week { r = max(1, r) }
        return (min(max(0, r), lastRow), min(max(0, c), lastCol))
    }

    /// Pulsar en una celda: se entra a escribir donde se ha pulsado. Si se arrastra dentro, se coge texto;
    /// si el arrastre sale a otra celda, se cogen las celdas enteras (de la primera a la del puntero).
    private func trackCells(from down: NSEvent, at hit: (r: Int, c: Int)) {
        if !(editing?.r == hit.r && editing?.c == hit.c) { beginEdit(hit.r, hit.c) }
        guard let window else { return }
        func index(_ event: NSEvent) -> Int? {
            guard let view = cellText else { return nil }
            return view.characterIndexForInsertion(at: view.convert(event.locationInWindow, from: nil))
        }
        let start: Int? = index(down)
        if let start { cellText?.setSelectedRange(NSRange(location: start, length: 0)) }
        var cells = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let now = nearestCell(to: convert(event.locationInWindow, from: nil))
            if !cells, now.r != hit.r || now.c != hit.c {
                cells = true
                if cellText != nil { commitEdit() }
                window.makeFirstResponder(self)
            }
            if cells {
                if picked == nil || picked!.r1 != now.r || picked!.c1 != now.c { picked = (hit.r, hit.c, now.r, now.c) }
            } else if let start, let end = index(event), let view = cellText {
                view.setSelectedRange(NSRange(location: min(start, end), length: abs(end - start)))
            }
            if event.type == .leftMouseUp { break }
        }
    }

    // MARK: Varias celdas cogidas

    private func pickedPlain() -> String? {
        guard let rs = pickedRows, let cs = pickedCols else { return nil }
        var lines: [String] = []
        for r in rs where r < rows.count {
            var line: [String] = []
            for c in cs {
                let text = c < rows[r].count ? SimpleTable.split(rows[r][c]).text : ""
                let plain = Self.attributed(text, header: false).string
                line.append(plain.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " "))
            }
            lines.append(line.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    private func copyPicked() {
        guard let text = pickedPlain() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Cambia las celdas cogidas de una vez (un solo paso de deshacer).
    private func changePicked(_ change: (String) -> String) {
        guard let rs = pickedRows, let cs = pickedCols else { return }
        var copy = rows
        for r in rs where r < copy.count {
            for c in cs {
                while copy[r].count <= c { copy[r].append("") }
                copy[r][c] = change(copy[r][c])
            }
        }
        if copy != rows { onChange?(copy) }
    }

    private func clearPicked() {
        changePicked { SimpleTable.compose(from: $0, color: SimpleTable.split($0).color, text: "") }
    }

    /// Pega texto con tabuladores y saltos (de otra tabla, de una hoja de cálculo) a partir de la primera celda cogida.
    private func pasteIntoPicked() {
        guard let rs = pickedRows, let cs = pickedCols, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        var copy = rows
        for (i, line) in lines.enumerated() {
            let r = rs.lowerBound + i
            guard r < copy.count else { break }
            for (j, value) in line.enumerated() {
                let c = cs.lowerBound + j
                guard c < (rows.first?.count ?? 0) else { break }
                while copy[r].count <= c { copy[r].append("") }
                copy[r][c] = SimpleTable.compose(from: copy[r][c], color: SimpleTable.split(copy[r][c]).color, text: Segments.escape(value))
            }
        }
        if copy != rows { onChange?(copy) }
    }

    override func keyDown(with event: NSEvent) {
        guard picked != nil else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 51, 117: clearPicked()          // borrar
        case 53: picked = nil                // esc
        default: super.keyDown(with: event)
        }
    }

    override func resignFirstResponder() -> Bool {
        if picked != nil { picked = nil }
        return super.resignFirstResponder()
    }

    /// El borde (entre filas o entre columnas) más cercano al puntero.
    private func nearestEdge(_ edges: [CGFloat], _ value: CGFloat) -> Int {
        var best = 0
        for (i, edge) in edges.enumerated() where abs(edge - value) < abs(edges[best] - value) { best = i }
        return best
    }

    private func trackHandle(from start: NSPoint, isRow: Bool, index: Int) {
        var dragging = false
        // Cualquier fila se puede mover, también la primera; la que quede arriba hace de cabecera.
        let movable = true
        // Un pulso periódico mantiene vivo el arrastre con el ratón quieto en un borde: la página sigue deslizándose.
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.016)
        defer { NSEvent.stopPeriodicEvents() }
        dragGrab = isRow ? start.y - (oy + rowY[index]) : start.x - (ox + colX[index])
        while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            let inWindow = event.type == .periodic ? (window?.mouseLocationOutsideOfEventStream ?? .zero) : event.locationInWindow
            if event.type == .periodic {
                guard dragging, edgeScroll(isRow: isRow, mouseInWindow: inWindow) else { continue }
            }
            let p = convert(inWindow, from: nil)
            if event.type == .leftMouseUp { break }
            if movable, !dragging, hypot(p.x - start.x, p.y - start.y) > 3 { dragging = true; dragBand = (isRow, index); NSCursor.closedHand.set() }
            if dragging {
                dragAt = isRow ? p.y : p.x
                dropLine = isRow ? nearestEdge(rowY, p.y - oy) : nearestEdge(colX, p.x - ox)
                // En un calendario en blanco nada se cuela por encima de los días.
                if isRow, week, let line = dropLine { dropLine = max(1, line) }
                needsDisplay = true
                displayIfNeeded()
            }
        }
        NSCursor.arrow.set()
        let target = dropLine
        dragBand = nil
        dropLine = nil
        needsDisplay = true
        if dragging {
            let what = isRow ? "fila" : "columna"
            guard let target else { Journal.log("Tabla: arrastra la \(what) \(index + 1) y la suelta sin destino (no había línea de destino)"); return }
            let dest = target > index ? target - 1 : target
            guard dest != index else { Journal.log("Tabla: arrastra la \(what) \(index + 1) y la suelta en su mismo sitio"); return }
            Journal.log("Tabla: mueve la \(what) \(index + 1) al puesto \(dest + 1) (de \(isRow ? rows.count : (rows.first?.count ?? 0)))")
            if isRow {
                var copy = rows
                guard index < copy.count else { return }
                let row = copy.remove(at: index)
                copy.insert(row, at: min(dest, copy.count))
                onChange?(SimpleTable.carryWidths(from: rows, to: copy))
            } else {
                onChange?(rows.map { row in
                    var x = row
                    guard index < x.count else { return x }
                    let cell = x.remove(at: index)
                    x.insert(cell, at: min(dest, x.count))
                    return x
                })
            }
        } else {
            let menu = NSMenu()
            if isRow { rowItems(index, into: menu) } else { columnItems(index, into: menu) }
            guard menu.items.count > 0 else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: start.x, y: start.y + 6), in: self)
        }
    }

    private func addRow() { onChange?(rows + [Array(repeating: "", count: rows.first?.count ?? 1)]) }
    private func addColumn() {
        let n = (rows.first?.count ?? 0) + 1
        onChange?(rows.enumerated().map { i, r in r + [i == 0 ? "Columna \(n)" : ""] })
    }

    private func colorMenu(_ title: String, _ paint: @escaping (String?) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(ClosureItem("Sin color") { paint(nil) })
        for (name, label) in SimpleTable.palette { sub.addItem(ClosureItem(label) { paint(name) }) }
        item.submenu = sub
        return item
    }

    private func rowItems(_ r: Int, into menu: NSMenu) {
        let rows = self.rows
        let cols = rows.first?.count ?? 1
        let change: ([[String]]) -> Void = { [weak self] in self?.onChange?($0) }
        if r > 0 { menu.addItem(ClosureItem("Insertar fila encima") { var c = rows; c.insert(Array(repeating: "", count: cols), at: r); change(c) }) }
        menu.addItem(ClosureItem("Insertar fila debajo") { var c = rows; c.insert(Array(repeating: "", count: cols), at: r + 1); change(c) })
        if r > 0 {
            menu.addItem(ClosureItem("Duplicar fila") { var c = rows; c.insert(rows[r], at: r + 1); change(c) })
            if !(week && r == 1) {
                menu.addItem(ClosureItem("Subir fila") { var c = rows; c.swapAt(r, r - 1); change(SimpleTable.carryWidths(from: rows, to: c)) })
            }
            if r < rows.count - 1 { menu.addItem(ClosureItem("Bajar fila") { var c = rows; c.swapAt(r, r + 1); change(c) }) }
        }
        if r == 0, rows.count > 1, !week {
            menu.addItem(ClosureItem("Bajar fila") { var c = rows; c.swapAt(0, 1); change(SimpleTable.carryWidths(from: rows, to: c)) })
        }
        menu.addItem(colorMenu("Color de la fila") { name in
            var c = rows
            c[r] = c[r].map { SimpleTable.compose(from: $0, color: name, text: SimpleTable.split($0).text) }
            change(c)
        })
        if r > 0 {
            menu.addItem(.separator())
            menu.addItem(ClosureItem("Eliminar fila") { var c = rows; c.remove(at: r); change(c) })
        }
    }

    private func columnItems(_ c: Int, into menu: NSMenu) {
        let rows = self.rows
        let cols = rows.first?.count ?? 1
        let change: ([[String]]) -> Void = { [weak self] in self?.onChange?($0) }
        menu.addItem(ClosureItem("Insertar columna a la izquierda") { change(rows.map { var x = $0; x.insert("", at: min(c, x.count)); return x }) })
        menu.addItem(ClosureItem("Insertar columna a la derecha") { change(rows.map { var x = $0; x.insert("", at: min(c + 1, x.count)); return x }) })
        menu.addItem(ClosureItem("Duplicar columna") { change(rows.map { var x = $0; if c < x.count { x.insert(x[c], at: c + 1) }; return x }) })
        if c > 0 { menu.addItem(ClosureItem("Mover a la izquierda") { change(rows.map { var x = $0; if c < x.count { x.swapAt(c, c - 1) }; return x }) }) }
        if c < cols - 1 { menu.addItem(ClosureItem("Mover a la derecha") { change(rows.map { var x = $0; if c + 1 < x.count { x.swapAt(c, c + 1) }; return x }) }) }
        menu.addItem(colorMenu("Color de la columna") { name in
            change(rows.map { var x = $0; if c < x.count { x[c] = SimpleTable.compose(from: x[c], color: name, text: SimpleTable.split(x[c]).text) }; return x })
        })
        if cols > 1 {
            menu.addItem(.separator())
            menu.addItem(ClosureItem("Eliminar columna") { change(rows.map { var x = $0; if c < x.count { x.remove(at: c) }; return x }) })
        }
    }

    /// Arrastrar el borde de una columna: el ancho se ve cambiar mientras se mueve y se guarda al soltar.
    private func trackWidth(of c: Int, from start: NSPoint) {
        if cellText != nil { commitEdit() }
        guard let window, !rows.isEmpty, c + 1 < colX.count else { return }
        let before = rows
        let startWidth = colX[c + 1] - colX[c]
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = convert(event.locationInWindow, from: nil)
            let width = Int(max(48, min(900, startWidth + p.x - start.x)).rounded())
            var copy = rows
            while copy[0].count <= c { copy[0].append("") }
            copy[0][c] = "{w:\(width)} " + SimpleTable.withoutWidth(copy[0][c])
            if copy != rows { rows = copy }
            NSCursor.resizeLeftRight.set()
            if event.type == .leftMouseUp { break }
        }
        if rows != before { onChange?(rows) }
    }

    /// Arrastrar los días de un calendario en blanco mueve el bloque entero, igual que cogerlo de su flecha.
    private func trackBlock(from down: NSEvent) {
        guard let window, let content = window.contentView, onBlockDrag != nil else { return }
        let start = down.locationInWindow
        var dragging = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { break }
            let at = event.locationInWindow
            if !dragging, hypot(at.x - start.x, at.y - start.y) > 4 { dragging = true; NSCursor.closedHand.set() }
            guard dragging else { continue }
            // El punto, medido desde arriba a la izquierda de la ventana, y de ahí al espacio de los bloques.
            var p = content.convert(at, from: nil)
            if !content.isFlipped { p.y = content.bounds.height - p.y }
            let origin = BlockGhost.shared.origin
            onBlockDrag?(CGPoint(x: p.x - origin.x, y: p.y - origin.y))
        }
        if dragging { onBlockDrop?() }
        NSCursor.arrow.set()
    }

    /// Arrastrar el borde de abajo de una fila de un calendario en blanco: se ve estirarse y se guarda al soltar.
    private func trackHeight(of r: Int, from start: NSPoint) {
        if cellText != nil { commitEdit() }
        guard let window, r > 0, r < rows.count, r + 1 < rowY.count else { return }
        let before = rows
        let startHeight: CGFloat = rowY[r + 1] - rowY[r]
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = convert(event.locationInWindow, from: nil)
            let wanted: CGFloat = startHeight + p.y - start.y
            let height = Int(max(60, min(2000, wanted)).rounded())
            var copy = rows
            if copy[r].isEmpty { copy[r].append("") }
            copy[r][0] = SimpleTable.settingHeight(copy[r][0], height)
            if copy != rows { rows = copy }
            NSCursor.resizeUpDown.set()
            if event.type == .leftMouseUp { break }
        }
        if rows != before { onChange?(rows) }
    }

    /// Entra a escribir en una celda. El texto se queda como estaba —mismo tamaño, misma negrita, mismo color—
    /// y el cursor cae donde se ha pulsado, como en Notion.
    private func beginEdit(_ r: Int, _ c: Int, click: NSEvent? = nil) {
        if cellText != nil { commitEdit() }
        guard r < rows.count, r < texts.count, c < texts[r].count else { return }
        if week, r == 0 { window?.makeFirstResponder(self); return }
        let view = CellTextView(frame: editorFrame(r, c))
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.focusRingType = .none
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.insertionPointColor = .labelColor
        view.textStorage?.setAttributedString(texts[r][c])
        view.typingAttributes = Self.baseAttributes(header: r == 0)
        view.plainAttributes = Self.baseAttributes(header: r == 0)
        view.delegate = self
        addSubview(view)
        cellText = view
        editing = (r, c)
        editOriginal = SimpleTable.split(c < rows[r].count ? rows[r][c] : "").text
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            liveHeight = ceil(layout.usedRect(for: container).height)
        }
        needsDisplay = true
        window?.makeFirstResponder(view)
        if let click { view.mouseDown(with: click) } else { view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0)) }
    }

    override var acceptsFirstResponder: Bool { true }

    /// La altura del texto la última vez que se recolocó la tabla mientras se escribía.
    private var liveHeight: CGFloat = 0

    /// Lo escrito hasta ahora, ya en Markdown.
    private func liveText() -> String? { cellText.map { Self.markdown(from: $0.attributedString()) } }

    /// Mientras se escribe, la fila crece o encoge con el texto. Se guarda al salir de la celda.
    func textDidChange(_ notification: Notification) {
        guard let e = editing, e.r < rows.count, let view = cellText, let layout = view.layoutManager, let container = view.textContainer else { return }
        // Solo se recoloca la tabla cuando el texto gana o pierde un renglón: teclear no debe costar nada.
        layout.ensureLayout(for: container)
        let needed = ceil(layout.usedRect(for: container).height)
        guard needed != liveHeight, let text = liveText() else { return }
        liveHeight = needed
        var copy = rows
        while copy[e.r].count <= e.c { copy[e.r].append("") }
        let fresh = SimpleTable.compose(from: copy[e.r][e.c], color: SimpleTable.split(copy[e.r][e.c]).color, text: text)
        guard fresh != copy[e.r][e.c] else { return }
        copy[e.r][e.c] = fresh
        rows = copy
    }

    func textDidEndEditing(_ notification: Notification) { commitEdit() }

    func textViewDidChangeSelection(_ notification: Notification) { updateCellBar() }

    /// Teclas dentro de la celda: Tab pasa a la siguiente, Intro baja a la de debajo, las flechas saltan de celda
    /// al llegar al borde del texto y Esc termina.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let e = editing else { return false }
        let cols = texts.first?.count ?? 0
        func go(_ r: Int, _ c: Int) -> Bool {
            guard r >= 0, r < texts.count, c >= 0, c < cols else { commitEdit(); window?.makeFirstResponder(self); return true }
            beginEdit(r, c)
            return true
        }
        switch selector {
        // Intro es un renglón más dentro de la misma celda (como en Notion). De celda se cambia con Tab o las flechas.
        case #selector(NSResponder.insertNewline(_:)): return false
        case #selector(NSResponder.insertTab(_:)): return e.c + 1 < cols ? go(e.r, e.c + 1) : go(e.r + 1, 0)
        case #selector(NSResponder.insertBacktab(_:)): return e.c > 0 ? go(e.r, e.c - 1) : go(e.r - 1, cols - 1)
        case #selector(NSResponder.cancelOperation(_:)):
            commitEdit()
            window?.makeFirstResponder(self)
            return true
        case #selector(NSResponder.moveUp(_:)):
            return onEdgeLine(textView, first: true) && e.r > (week ? 1 : 0) ? go(e.r - 1, e.c) : false
        case #selector(NSResponder.moveDown(_:)):
            return onEdgeLine(textView, first: false) && e.r + 1 < texts.count ? go(e.r + 1, e.c) : false
        default: return false
        }
    }

    /// ¿Está el cursor en el primer renglón de la celda (o en el último)?
    private func onEdgeLine(_ view: NSTextView, first: Bool) -> Bool {
        let length = (view.string as NSString).length
        guard length > 0, let layout = view.layoutManager, let container = view.textContainer else { return true }
        let location = min(view.selectedRange().location, length - 1)
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: location), effectiveRange: nil)
        let used = layout.usedRect(for: container)
        return first ? line.minY <= used.minY + 1 : line.maxY >= used.maxY - 1
    }

    /// Al seleccionar texto dentro de la celda sale la barrita de negrita y cursiva, como en el resto de la página.
    private func updateCellBar() {
        guard let text = cellText, let window, text.selectedRange().length > 0, window.firstResponder === text else {
            if FormatBar.shared.cellOwner === self { FormatBar.shared.hide() }
            return
        }
        FormatBar.shared.show(forCell: self, field: text, in: window, at: text.firstRect(forCharacterRange: text.selectedRange(), actualRange: nil)) { [weak self] kind in
            switch kind {
            case .bold: self?.toggleMark(.cellBold, trait: .boldFontMask)
            case .italic: self?.toggleMark(.cellItalic, trait: .italicFontMask)
            default: break
            }
        }
    }

    /// Pone o quita negrita o cursiva: en lo seleccionado, o en lo que se escriba a continuación si no hay nada seleccionado.
    private func toggleMark(_ key: NSAttributedString.Key, trait: NSFontTraitMask) {
        guard let text = cellText, let storage = text.textStorage else { return }
        let manager = NSFontManager.shared
        let sel = text.selectedRange()
        if sel.length == 0 {
            var typing = text.typingAttributes
            let turnOn = typing[key] == nil
            typing[key] = turnOn ? true : nil
            if let font = typing[.font] as? NSFont {
                typing[.font] = turnOn ? manager.convert(font, toHaveTrait: trait) : manager.convert(font, toNotHaveTrait: trait)
            }
            text.typingAttributes = typing
            return
        }
        var everywhere = true
        storage.enumerateAttribute(key, in: sel) { value, _, stop in
            if value == nil { everywhere = false; stop.pointee = true }
        }
        guard text.shouldChangeText(in: sel, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: sel) { value, range, _ in
            guard let font = value as? NSFont else { return }
            storage.addAttribute(.font, value: everywhere ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait), range: range)
        }
        if everywhere { storage.removeAttribute(key, range: sel) } else { storage.addAttribute(key, value: true, range: sel) }
        storage.endEditing()
        text.didChangeText()
    }

    /// ⌘B y ⌘I mientras se escribe en una celda.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let text = cellText, window?.firstResponder === text {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "b": toggleMark(.cellBold, trait: .boldFontMask); return true
                case "i": toggleMark(.cellItalic, trait: .italicFontMask); return true
                default: break
                }
            }
        }
        // Con varias celdas cogidas: copiar, cortar, pegar. ⌘A con la tabla pulsada las coge todas.
        if window?.firstResponder === self, editable {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c" where picked != nil: copyPicked(); return true
                case "x" where picked != nil: copyPicked(); clearPicked(); return true
                case "v" where picked != nil: pasteIntoPicked(); return true
                case "a" where rows.count > (week ? 1 : 0):
                    picked = (week ? 1 : 0, 0, rows.count - 1, max(0, (rows.first?.count ?? 1) - 1))
                    return true
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘Z y ⇧⌘Z con una celda abierta. Si en la celda hay algo que deshacer, se deshace ahí y no hace falta más
    /// (devuelve true). Si no, la celda se cierra sin guardar para que el deshacer de la página no se encuentre
    /// después con un texto viejo que volvería a guardarse encima.
    func undoInCell(redo: Bool) -> Bool {
        guard let text = cellText, let manager = text.undoManager else { return false }
        if redo ? manager.canRedo : manager.canUndo {
            if redo { manager.redo() } else { manager.undo() }
            return true
        }
        if liveText() == editOriginal { cancelEdit(); window?.makeFirstResponder(self) } else { commitEdit(); window?.makeFirstResponder(self) }
        return false
    }

    /// La tabla abierta en la que se está escribiendo ahora mismo, si la hay.
    static var beingEdited: TableGridView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        return text.superview as? TableGridView
    }

    /// Contenido nuevo desde fuera (deshacer, un asistente, otra ventana). Si cambia justo la celda en la que se está
    /// escribiendo, lo escrito ya no vale: se suelta sin guardar, para no pisar lo que acaba de llegar.
    func adopt(_ fresh: [[String]]) {
        if let e = editing {
            let incoming: String? = e.r < fresh.count && e.c < fresh[e.r].count ? SimpleTable.split(fresh[e.r][e.c]).text : nil
            if incoming != editOriginal, incoming != liveText() { cancelEdit() }
        }
        rows = fresh
    }

    /// Da por bueno lo escrito y lo guarda si ha cambiado.
    private func commitEdit() {
        guard let e = editing, let new = liveText() else { return }
        cancelEdit()
        guard e.r < rows.count else { return }
        if new != editOriginal { set(e.r, e.c, color: SimpleTable.split(e.c < rows[e.r].count ? rows[e.r][e.c] : "").color, text: new) }
    }

    private func cancelEdit() {
        if FormatBar.shared.cellOwner === self { FormatBar.shared.hide() }
        let view = cellText
        cellText = nil
        editing = nil
        view?.delegate = nil
        DispatchQueue.main.async { view?.removeFromSuperview() }
        needsDisplay = true
    }

    private func set(_ r: Int, _ c: Int, color: String?, text: String) {
        var copy = rows
        while copy[r].count <= c { copy[r].append("") }
        copy[r][c] = SimpleTable.compose(from: copy[r][c], color: color, text: text)
        onChange?(copy)
    }

    // MARK: Menú (clic derecho)

    override func menu(for event: NSEvent) -> NSMenu? {
        guard editable, let hit = cell(at: convert(event.locationInWindow, from: nil)), hit.r < rows.count else { return nil }
        let r = hit.r, c = hit.c
        // Sobre varias celdas cogidas, el menú es para todas ellas.
        if isPicked(r, c), let rs = pickedRows, let cs = pickedCols, rs.count * cs.count > 1 {
            let many = NSMenu()
            many.addItem(colorMenu("Color de las celdas") { [weak self] name in
                self?.changePicked { SimpleTable.compose(from: $0, color: name, text: SimpleTable.split($0).text) }
            })
            many.addItem(.separator())
            many.addItem(ClosureItem("Copiar") { [weak self] in self?.copyPicked() })
            many.addItem(ClosureItem("Vaciar celdas") { [weak self] in self?.clearPicked() })
            return many
        }
        if picked != nil { picked = nil }
        let parts = SimpleTable.split(c < rows[r].count ? rows[r][c] : "")
        let menu = NSMenu()
        menu.addItem(colorMenu("Color de la celda") { [weak self] name in self?.set(r, c, color: name, text: parts.text) })
        menu.addItem(.separator())
        if week {
            if r > 0 {
                rowItems(r, into: menu)
                if SimpleTable.height(of: rows[r].first ?? "") != nil {
                    let rows = self.rows
                    menu.addItem(ClosureItem("Alto normal") { [weak self] in
                        var copy = rows
                        copy[r][0] = SimpleTable.settingHeight(copy[r][0], nil)
                        self?.onChange?(copy)
                    })
                }
                menu.addItem(.separator())
            }
            menu.addItem(ClosureItem("Quitar calendario") { [weak self] in self?.onRemove?() })
            return menu
        }
        rowItems(r, into: menu)
        menu.addItem(.separator())
        columnItems(c, into: menu)
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Quitar tabla") { [weak self] in self?.onRemove?() })
        return menu
    }
}
