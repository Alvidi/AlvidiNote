import SwiftUI
import AppKit

// MARK: - Varios bloques a la vez (como en Notion)
//
// La página se mira como una fila de piezas en orden: cada línea de un texto es una pieza, y cada bloque
// (tabla, base de datos, subpágina, código, fila, cubo…) es otra. Lo elegido se borra, se copia, se duplica o
// se mueve de una vez; después la página se vuelve a montar juntando en un texto las líneas que quedan seguidas.
// Todo pasa por el Markdown de siempre: el archivo sigue igual de legible.

enum PagePieces {
    /// Una pieza: la línea `line` del texto `seg`, o el bloque `seg` entero (`line` vacío).
    struct Key: Hashable {
        let seg: UUID
        let line: Int?
    }

    enum Piece: Equatable {
        /// Una línea y el texto del que viene.
        case line(String, of: UUID)
        case block(Segment)
    }

    struct Item {
        let key: Key
        let piece: Piece
    }

    /// Todas las piezas de la página, en orden.
    static func items(_ segs: [Segment]) -> [Item] {
        var out: [Item] = []
        for seg in segs {
            if case .text(let id, let t) = seg {
                for (i, l) in t.components(separatedBy: "\n").enumerated() {
                    out.append(Item(key: Key(seg: id, line: i), piece: .line(l, of: id)))
                }
            } else {
                out.append(Item(key: Key(seg: seg.id, line: nil), piece: .block(seg)))
            }
        }
        return out
    }

    /// Vuelve a montar la página con estas piezas: las líneas seguidas forman un texto. Un texto que queda igual
    /// que antes conserva su nombre (no se vuelve a montar); uno cambiado estrena nombre para que se vea entero.
    /// Devuelve también dónde ha quedado cada pieza.
    static func build(_ pieces: [Piece], from old: [Segment]) -> (segs: [Segment], keys: [Key]) {
        var originals: [UUID: String] = [:]
        for case .text(let id, let t) in old { originals[id] = t }
        var out: [Segment] = []
        var keys: [Key] = []
        var used: Set<UUID> = []
        var lines: [String] = []
        var sources: [UUID] = []
        func flush() {
            guard !lines.isEmpty else { return }
            let text = lines.joined(separator: "\n")
            var id = UUID()
            if let first = sources.first, sources.allSatisfy({ $0 == first }), originals[first] == text, !used.contains(first) { id = first }
            used.insert(id)
            out.append(.text(id: id, text))
            for i in lines.indices { keys.append(Key(seg: id, line: i)) }
            lines = []
            sources = []
        }
        for p in pieces {
            switch p {
            case .line(let l, let src):
                lines.append(l)
                sources.append(src)
            case .block(let seg):
                flush()
                out.append(seg)
                keys.append(Key(seg: seg.id, line: nil))
            }
        }
        flush()
        return (Segments.normalized(out), keys)
    }

    /// Las piezas elegidas, en el orden de la página.
    static func picked(_ keys: Set<Key>, in segs: [Segment]) -> [Item] {
        items(segs).filter { keys.contains($0.key) }
    }

    static func delete(_ keys: Set<Key>, in segs: [Segment]) -> [Segment] {
        build(items(segs).filter { !keys.contains($0.key) }.map(\.piece), from: segs).segs
    }

    /// Las subpáginas y bases de datos (sus nombres de archivo) que lleva lo elegido, también dentro de filas y cubos.
    static func pageIds(_ keys: Set<Key>, in segs: [Segment]) -> [String] {
        var out: [String] = []
        func collect(_ seg: Segment) {
            switch seg {
            case .database(_, let db): out.append(db)
            case .pageLink(_, let page): out.append(String(page.split(separator: " ").first ?? ""))
            case .row(_, let list), .box(_, _, let list): list.forEach(collect)
            default: break
            }
        }
        for seg in segs where keys.contains(Key(seg: seg.id, line: nil)) { collect(seg) }
        return out
    }

    /// Lleva lo elegido justo antes de la pieza `before` (sin ella: al final de la página). Devuelve la página y
    /// dónde han quedado las piezas movidas.
    static func move(_ keys: Set<Key>, before target: Key?, in segs: [Segment]) -> (segs: [Segment], keys: Set<Key>)? {
        let all = items(segs)
        let moving = all.filter { keys.contains($0.key) }
        guard !moving.isEmpty else { return nil }
        // Si el destino es una de las piezas que se mueven, vale la primera de después que se queda quieta.
        var anchor = target
        if let t = target, keys.contains(t), let i = all.firstIndex(where: { $0.key == t }) {
            anchor = all[i...].first(where: { !keys.contains($0.key) })?.key
        }
        let rest = all.filter { !keys.contains($0.key) }
        let at = anchor.flatMap { a in rest.firstIndex { $0.key == a } } ?? rest.count
        var pieces = rest.map(\.piece)
        pieces.insert(contentsOf: moving.map(\.piece), at: at)
        let built = build(pieces, from: segs)
        return (built.segs, Set(built.keys[at..<(at + moving.count)]))
    }

    /// La pieza que va justo después de `key` (sin ella: no hay más).
    static func after(_ key: Key, in segs: [Segment]) -> Key? {
        let all = items(segs)
        guard let i = all.firstIndex(where: { $0.key == key }), i + 1 < all.count else { return nil }
        return all[i + 1].key
    }

    /// Sube (-1) o baja (1) lo elegido una pieza, saltando por encima de la de al lado.
    static func shift(_ keys: Set<Key>, by delta: Int, in segs: [Segment]) -> (segs: [Segment], keys: Set<Key>)? {
        let all = items(segs)
        guard let first = all.firstIndex(where: { keys.contains($0.key) }),
              let last = all.lastIndex(where: { keys.contains($0.key) }) else { return nil }
        if delta < 0 {
            guard first > 0 else { return nil }
            return move(keys, before: all[first - 1].key, in: segs)
        }
        guard last + 1 < all.count else { return nil }
        return move(keys, before: last + 2 < all.count ? all[last + 2].key : nil, in: segs)
    }

    /// Una copia del bloque con nombres nuevos (también lo de dentro de una fila o un cubo).
    static func fresh(_ seg: Segment) -> Segment {
        switch seg {
        case .text(_, let t): return .text(id: UUID(), t)
        case .table(_, let rows): return .table(id: UUID(), rows)
        case .database(_, let db): return .database(id: UUID(), db)
        case .pageLink(_, let page): return .pageLink(id: UUID(), page)
        case .code(_, let lang, let text): return .code(id: UUID(), lang: lang, text: text)
        case .widget(_, let kind): return .widget(id: UUID(), kind)
        case .link(_, let name, let target): return .link(id: UUID(), name: name, target: target)
        case .row(_, let items): return .row(id: UUID(), items.map(fresh))
        case .box(_, let title, let items): return .box(id: UUID(), title: title, items.map(fresh))
        case .note(_, let kind, let head, let text, let open): return .note(id: UUID(), kind: kind, head: head, text: text, open: open)
        }
    }

    /// Lleva dentro una subpágina o una base de datos: duplicarlo dejaría dos enlaces a la misma página.
    static func linksPages(_ seg: Segment) -> Bool {
        switch seg {
        case .pageLink, .database: return true
        case .row(_, let items), .box(_, _, let items): return items.contains(where: linksPages)
        default: return false
        }
    }

    /// Lo elegido otra vez, justo debajo. Las subpáginas y bases de datos no se copian así (se duplican una a una
    /// con su menú, que copia la página entera). Devuelve la página, las copias y cuántas cosas se han saltado.
    static func duplicate(_ keys: Set<Key>, in segs: [Segment]) -> (segs: [Segment], keys: Set<Key>, skipped: Int) {
        let all = items(segs)
        guard let last = all.lastIndex(where: { keys.contains($0.key) }) else { return (segs, [], 0) }
        var copies: [Piece] = []
        var skipped = 0
        for item in all where keys.contains(item.key) {
            switch item.piece {
            case .line(let l, _): copies.append(.line(l, of: UUID()))
            case .block(let seg):
                if linksPages(seg) { skipped += 1 } else { copies.append(.block(fresh(seg))) }
            }
        }
        var pieces = all.map(\.piece)
        pieces.insert(contentsOf: copies, at: last + 1)
        let built = build(pieces, from: segs)
        return (built.segs, Set(built.keys[(last + 1)..<(last + 1 + copies.count)]), skipped)
    }

    /// Cambia cada línea elegida (los bloques se quedan como están). Devuelve la página y dónde ha quedado lo elegido.
    static func mapLines(_ keys: Set<Key>, in segs: [Segment], _ change: (String) -> String) -> (segs: [Segment], keys: Set<Key>) {
        let all = items(segs)
        let pieces: [Piece] = all.map { item in
            if keys.contains(item.key), case .line(let l, let src) = item.piece {
                let changed = change(l)
                return .line(changed, of: changed == l ? src : UUID())
            }
            return item.piece
        }
        let built = build(pieces, from: segs)
        return (built.segs, Set(all.indices.filter { keys.contains(all[$0].key) }.map { built.keys[$0] }))
    }

    /// El Markdown de lo elegido, tal como iría en el archivo.
    static func markdown(_ keys: Set<Key>, in segs: [Segment]) -> String {
        var out: [Segment] = []
        var lines: [String] = []
        for item in picked(keys, in: segs) {
            switch item.piece {
            case .line(let l, _): lines.append(l)
            case .block(let seg):
                if !lines.isEmpty { out.append(.text(id: UUID(), lines.joined(separator: "\n"))); lines = [] }
                out.append(seg)
            }
        }
        if !lines.isEmpty { out.append(.text(id: UUID(), lines.joined(separator: "\n"))) }
        // Sin el texto vacío de los bordes que `serialize` se saltaría de todos modos.
        return Segments.serialize(out)
    }

    /// Pega Markdown con bloques (una tabla, una subpágina…) dentro de un texto: el texto se parte y los bloques
    /// quedan en medio, ya montados. Sin bloques que montar, nada (se pega como texto, como siempre).
    static func paste(_ md: String, into textId: UUID, range: NSRange, in segs: [Segment]) -> [Segment]? {
        guard let i = segs.firstIndex(where: { $0.id == textId }), case .text(_, let t) = segs[i] else { return nil }
        var parsed = Segments.parse(md)
        if case .text(_, let s)? = parsed.first, s.isEmpty { parsed.removeFirst() }
        if case .text(_, let s)? = parsed.last, s.isEmpty { parsed.removeLast() }
        guard parsed.contains(where: { !$0.isText }) else { return nil }
        let ns = t as NSString
        let start = min(max(0, range.location), ns.length)
        let end = min(max(start, NSMaxRange(range)), ns.length)
        let before = ns.substring(to: start).trimmingCharacters(in: .newlines)
        let after = ns.substring(from: end).trimmingCharacters(in: .newlines)
        var middle: [Segment] = parsed
        if !before.isEmpty { middle.insert(.text(id: UUID(), before), at: 0) }
        if !after.isEmpty { middle.append(.text(id: UUID(), after)) }
        var list = segs
        list.replaceSubrange(i...i, with: middle)
        return Segments.normalized(list)
    }

    /// ¿Hay algo en este Markdown que, pegado, deba montarse como bloque?
    static func hasBlocks(_ md: String) -> Bool {
        guard md.contains("|") || md.contains("<!--") || md.contains("```") else { return false }
        return Segments.parse(md).contains { !$0.isText }
    }
}

// MARK: - Lo elegido en la página que se ve

/// Lo que se pide desde un texto de la página.
enum PickRequest {
    /// ⇧ + clic en la flecha de una línea: elegir desde lo ya elegido (o desde el cursor) hasta ella.
    case extend(Int)
    /// ⌘ + clic en la flecha de una línea: añadirla o quitarla.
    case toggle(Int)
    /// Esc escribiendo: las líneas donde está el cursor pasan a estar elegidas, como bloques.
    case lines(ClosedRange<Int>)
    /// Clic en la flecha de una línea elegida: el menú de todo lo elegido.
    case menu
    /// Lo elegido se suelta entre dos líneas de un texto de la página: (el texto, el hueco).
    case moveTo(UUID, Int)
    /// Un clic normal en otra flecha: se deja de elegir.
    case release
    /// Se pulsa en el margen de una línea (donde sale el «+») y se arrastra: un recuadro para elegir, desde ahí.
    case box(NSEvent)
    /// Seleccionando texto, el ratón sale de ese texto hacia otro bloque: desde la línea donde se pulsó se pasa a
    /// elegir bloques enteros, como en Notion.
    case sweep(Int)
}

@MainActor
final class BlockPick: ObservableObject {
    @Published private(set) var keys: Set<PagePieces.Key> = []
    /// La de la última página abierta (para la prueba automática de la copia de pruebas).
    static weak var latest: BlockPick?
    /// Desde dónde se elige con ⇧.
    private(set) var anchor: PagePieces.Key?

    enum Action {
        case delete, copy, cut, duplicate, clear
        /// Intro: dejar de elegir y volver a escribir en la primera línea elegida.
        case edit
        case shift(Int)
        /// Con ⇧↑ / ⇧↓: una pieza más (o menos) por arriba o por abajo.
        case grow(Int)
        /// Con ↑ / ↓: elegir solo la pieza de arriba o la de abajo.
        case step(Int)
    }

    /// Lo que la página hace con lo elegido.
    var act: ((Action) -> Void)?
    /// ¿El clic cae en la flecha de una línea o de un bloque? (Esos clics los atiende la propia flecha).
    var onHandle: ((NSEvent) -> Bool)?
    /// Un clic (izquierdo o derecho) en la ventana, antes que nadie: la página mira si empieza un recuadro, si se lleva
    /// lo elegido o si es el botón derecho sobre ello. Devuelve si lo ha atendido.
    var onPress: ((NSEvent) -> Bool)?
    /// Dónde se ve ahora cada pieza de la página (para la prueba automática del recuadro).
    var spots: (() -> [PieceSpot])?

    private var keyMonitor: Any?
    private var pressMonitor: Any?

    var isEmpty: Bool { keys.isEmpty }
    var count: Int { keys.count }

    /// Elige estas piezas. `anchor` es desde dónde se sigue eligiendo con ⇧ (sin él: la primera de la página).
    func set(_ new: Set<PagePieces.Key>, anchor: PagePieces.Key?) {
        if new.isEmpty {
            clear()
            return
        }
        self.anchor = anchor.flatMap { new.contains($0) ? $0 : nil }
        if keys != new { keys = new }
        MarkdownTextView.showPicked(new)
        watch()
    }

    func clear() {
        anchor = nil
        if !keys.isEmpty { keys = [] }
        MarkdownTextView.showPicked([])
        unwatch()
    }

    /// Desde lo elegido (o desde `from`) hasta `key`, en el orden de la página.
    func extend(to key: PagePieces.Key, order: [PagePieces.Key], from: PagePieces.Key?) {
        let start = anchor ?? order.first(where: { keys.contains($0) }) ?? from ?? key
        guard let a = order.firstIndex(of: start), let b = order.firstIndex(of: key) else {
            set([key], anchor: key)
            return
        }
        set(Set(order[min(a, b)...max(a, b)]), anchor: start)
    }

    func toggle(_ key: PagePieces.Key) {
        var now = keys
        if now.contains(key) { now.remove(key) } else { now.insert(key) }
        set(now, anchor: anchor ?? key)
    }

    /// Mientras la página se ve, sus clics se miran antes que nadie: un arrastre desde un hueco dibuja el recuadro,
    /// lo elegido se puede llevar o abrir su menú con el botón derecho, y un clic en otro sitio lo suelta.
    func listen() {
        guard pressMonitor == nil else { return }
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            let taken = MainActor.assumeIsolated { () -> Bool in
                // Solo cuentan los clics que caen dentro de la ventana: hay programas que mandan pulsaciones sin sitio
                // (muy lejos, fuera de la pantalla) y no deben soltar lo elegido.
                guard let window = event.window, NSRect(origin: .zero, size: window.frame.size).contains(event.locationInWindow) else { return false }
                if self.onPress?(event) == true { return true }
                if !self.keys.isEmpty, self.onHandle?(event) != true { self.clear() }
                return false
            }
            return taken ? nil : event
        }
    }

    func deafen() {
        if let m = pressMonitor { NSEvent.removeMonitor(m); pressMonitor = nil }
    }

    /// Mientras hay algo elegido, el teclado se mira antes que nadie: Borrar, ⌘C, ⌘X, ⌘D, Esc y las flechas actúan
    /// sobre lo elegido; cualquier otra tecla lo suelta. (Los clics los mira `listen`.)
    private func watch() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let eaten = MainActor.assumeIsolated { self.key(event) }
                return eaten ? nil : event
            }
        }
    }

    private func unwatch() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    /// ¿Se queda la tecla? (si no, sigue su camino).
    private func key(_ event: NSEvent) -> Bool {
        guard !keys.isEmpty, event.window?.attachedSheet == nil, event.window?.isKeyWindow != false else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch event.keyCode {
        case 53:                                                            // Esc
            act?(.clear)
            return true
        case 36, 76:                                                        // Intro
            if flags.isEmpty { act?(.edit); return true }
        case 51, 117:                                                       // Borrar, Suprimir
            if flags.isEmpty { act?(.delete); return true }
        case 126, 125:                                                      // ↑ ↓
            let d = event.keyCode == 126 ? -1 : 1
            if flags == [.command, .shift] || flags == [.option, .shift] { act?(.shift(d)); return true }
            if flags == .shift { act?(.grow(d)); return true }
            if flags.isEmpty { act?(.step(d)); return true }
        default:
            break
        }
        if flags == .command {
            switch letter {
            case "c": act?(.copy); return true
            case "x": act?(.cut); return true
            case "d": act?(.duplicate); return true
            default: break
            }
        }
        // Cualquier otra tecla: se deja de elegir. Los atajos (⌘Z, ⌘S…) siguen su camino; una letra suelta, sin
        // texto donde escribirla, se queda aquí (si no, el Mac pitaría).
        clear()
        if flags.contains(.command) || flags.contains(.control) { return false }
        return !(event.window?.firstResponder is NSTextView)
    }
}

private struct BlockPickTapKey: EnvironmentKey { static let defaultValue: ((String) -> Bool)? = nil }
extension EnvironmentValues {
    /// Un clic en la flecha de un bloque, por si es para elegir varios: devuelve si lo ha atendido.
    var blockPickTap: ((String) -> Bool)? {
        get { self[BlockPickTapKey.self] }
        set { self[BlockPickTapKey.self] = newValue }
    }
}

// MARK: - Elegir con un recuadro y llevar lo elegido (como en Notion)

/// Una pieza de la página y dónde se ve, medida en lo que se desliza (de arriba abajo): no cambia al deslizar.
struct PieceSpot: Equatable {
    let key: PagePieces.Key
    let rect: CGRect
}

extension PagePieces {
    /// Las piezas que toca un recuadro que va de `top` a `bottom`. Solo cuenta la altura: un recuadro dibujado en el
    /// margen elige lo que tiene al lado, aunque no llegue a tocar el texto.
    static func touched(_ spots: [PieceSpot], top: CGFloat, bottom: CGFloat) -> [Key] {
        let lo = min(top, bottom), hi = max(top, bottom)
        return spots.filter { $0.rect.minY < hi - 1 && $0.rect.maxY > lo + 1 }.map(\.key)
    }

    /// Arrastrando desde un texto hasta fuera de él: de la pieza donde se empezó hasta la que hay a la altura `y`.
    static func sweep(_ spots: [PieceSpot], from start: Key, to y: CGFloat) -> [Key] {
        guard let a = spots.firstIndex(where: { $0.key == start }) else { return [] }
        let b = spots.lastIndex(where: { $0.rect.minY <= y }) ?? 0
        return spots[min(a, b)...max(a, b)].map(\.key)
    }

    /// Dónde caería lo elegido si se suelta a la altura `y`: justo antes de la primera pieza no elegida cuyo centro queda
    /// por debajo (nil: al final de la página), y a qué altura va la raya que lo enseña.
    static func drop(_ spots: [PieceSpot], picked: Set<Key>, at y: CGFloat) -> (before: Key?, line: CGFloat) {
        guard let i = spots.firstIndex(where: { !picked.contains($0.key) && $0.rect.midY > y }) else {
            return (nil, (spots.last?.rect.maxY ?? y) + 3)
        }
        let next = spots[i].rect
        let above = i > 0 ? spots[i - 1].rect.maxY : next.minY - 6
        return (spots[i].key, (above + next.minY) / 2)
    }
}

/// Lo que se desliza de una página: pasa puntos de la ventana a la página (de arriba abajo, sin que cuente lo que se
/// ha deslizado), la desliza sola cerca de los bordes y es donde se pinta el recuadro.
@MainActor
struct PageSpace {
    let scroll: NSScrollView
    private var doc: NSView { scroll.documentView ?? scroll.contentView }

    /// Lo alto de todo lo que se desliza.
    var height: CGFloat { doc.bounds.height }

    func point(window p: NSPoint) -> CGPoint {
        let q = doc.convert(p, from: nil)
        return CGPoint(x: q.x, y: doc.isFlipped ? q.y : doc.bounds.height - q.y)
    }

    func rect(window r: NSRect) -> CGRect {
        let a = point(window: r.origin), b = point(window: NSPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Un rectángulo de la página, donde se ve dentro de la zona (para pintar encima), recortado a lo visible.
    func shown(_ r: CGRect) -> NSRect {
        let native = NSRect(x: r.minX, y: doc.isFlipped ? r.minY : doc.bounds.height - r.maxY, width: r.width, height: r.height)
        let cut = scroll.convert(native, from: doc).intersection(scroll.contentView.frame)
        return cut.isNull ? .zero : cut
    }

    /// ¿Cae este punto de la ventana en lo que se ve de la página? (No en la barra de desplazamiento de la derecha.)
    func contains(window p: NSPoint) -> Bool {
        let q = scroll.convert(p, from: nil)
        let visible = scroll.contentView.frame
        return visible.contains(q) && q.x < visible.maxX - 16
    }

    /// Desliza la página cuando el puntero se acerca al borde de arriba o de abajo de lo visible, más rápido cuanto más
    /// cerca. Devuelve si se ha movido algo. (El deslizamiento automático de AppKit solo actúa al salir de la ventana, y
    /// con la ventana pegada al borde de la pantalla eso no se puede.)
    func edgeScroll(mouseInWindow: NSPoint) -> Bool {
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

    /// Sigue al ratón con el botón pulsado hasta que se suelta. `moved` recibe dónde está (en la página) al empezar,
    /// cada vez que se mueve y cada vez que la página se desliza sola por estar cerca de un borde.
    func follow(_ window: NSWindow, moved: (CGPoint) -> Void) {
        var last = window.mouseLocationOutsideOfEventStream
        if let now = NSApp.currentEvent, now.window === window, now.type == .leftMouseDragged { last = now.locationInWindow }
        moved(point(window: last))
        // Un pulso periódico mantiene el arrastre vivo con el ratón quieto: la página sigue deslizándose en el borde.
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.016)
        defer { NSEvent.stopPeriodicEvents() }
        while let ev = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if ev.type == .leftMouseUp { break }
            if ev.type == .periodic {
                guard edgeScroll(mouseInWindow: last) else { continue }
            } else {
                last = ev.locationInWindow
            }
            moved(point(window: last))
        }
    }

    /// Tras pulsar: espera a ver si el ratón se mueve (se arrastra) o se suelta sin moverse (un clic). El clic sigue su
    /// camino como si nada (`keepClick`), o se queda aquí para quien pregunta.
    static func dragStarts(_ event: NSEvent, keepClick: Bool = true) -> Bool {
        guard let window = event.window else { return false }
        let start = event.locationInWindow
        while let ev = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if ev.type == .leftMouseUp {
                if keepClick { NSApp.postEvent(ev, atStart: true) }
                return false
            }
            if hypot(ev.locationInWindow.x - start.x, ev.locationInWindow.y - start.y) > 4 { return true }
        }
        return false
    }
}

/// Lo que se pinta encima de la página mientras se arrastra: el recuadro, o la raya de dónde caerá lo elegido.
final class SweepMark: NSView {
    var line = false { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        if line {
            Theme.greenNS.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
            return
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        Theme.greenNS.withAlphaComponent(0.10).setFill()
        path.fill()
        Theme.greenNS.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
