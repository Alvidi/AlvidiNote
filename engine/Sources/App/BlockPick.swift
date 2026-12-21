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

    private var keyMonitor: Any?
    private var mouseMonitor: Any?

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

    /// Mientras hay algo elegido, el teclado y los clics se miran antes que nadie: Borrar, ⌘C, ⌘X, ⌘D, Esc y las
    /// flechas actúan sobre lo elegido; cualquier otra tecla o un clic fuera lo sueltan.
    private func watch() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let eaten = MainActor.assumeIsolated { self.key(event) }
                return eaten ? nil : event
            }
        }
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }
                MainActor.assumeIsolated {
                    if !self.keys.isEmpty, self.onHandle?(event) != true { self.clear() }
                }
                return event
            }
        }
    }

    private func unwatch() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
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
