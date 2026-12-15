import SwiftUI
import AppKit

final class PopMenu: NSObject {
    struct Item {
        let title: String
        let symbol: String
        let action: () -> Void
        /// Con hijos, la entrada abre un submenú.
        var children: [Item] = []
    }
    private static var current: PopMenu?
    private var actions: [() -> Void] = []

    /// `nil` es una raya separadora.
    static func show(_ items: [Item?]) {
        let holder = PopMenu()
        let menu = NSMenu()
        func make(_ item: Item) -> NSMenuItem {
            let line = NSMenuItem(title: item.title, action: item.children.isEmpty ? #selector(pick(_:)) : nil, keyEquivalent: "")
            line.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            if item.children.isEmpty {
                line.target = holder
                line.tag = holder.actions.count
                holder.actions.append(item.action)
            } else {
                let sub = NSMenu()
                item.children.forEach { sub.addItem(make($0)) }
                line.submenu = sub
            }
            return line
        }
        for item in items {
            guard let item else { menu.addItem(.separator()); continue }
            menu.addItem(make(item))
        }
        current = holder
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}

/// Desplaza la página sola mientras se arrastra algo y el puntero se acerca al borde de arriba o de abajo
/// (o lo pasa). Cuanto más cerca del borde, más deprisa.
final class DragAutoScroll {
    static let shared = DragAutoScroll()
    private var timer: Timer?
    private weak var scroll: NSScrollView?
    private var moved: ((CGFloat) -> Void)?
    private let edge: CGFloat = 90
    private let top: CGFloat = 26

    /// `moved` recibe cuánto se ha desplazado el contenido (positivo: hacia abajo), para recolocar lo arrastrado.
    func start(_ moved: @escaping (CGFloat) -> Void) {
        stop()
        self.moved = moved
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        scroll = nil
        moved = nil
    }

    /// La zona con desplazamiento vertical que hay bajo el puntero (la de la página, no la de una tabla ancha).
    private func find(in window: NSWindow, at p: CGPoint) -> NSScrollView? {
        var view = window.contentView?.hitTest(p)
        while let v = view {
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentView.bounds.height + 1 { return s }
            view = v.superview
        }
        return nil
    }

    private func tick() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let p = window.mouseLocationOutsideOfEventStream
        if scroll == nil { scroll = find(in: window, at: p) }
        guard let scroll, let doc = scroll.documentView else { return }
        let clip = scroll.contentView
        let frame = scroll.convert(scroll.bounds, to: nil)   // en la ventana: y crece hacia arriba
        var speed: CGFloat = 0
        guard p.x >= frame.minX, p.x <= frame.maxX else { return }
        if p.y > frame.maxY - edge { speed = -min(1, (p.y - (frame.maxY - edge)) / edge) }
        else if p.y < frame.minY + edge { speed = min(1, ((frame.minY + edge) - p.y) / edge) }
        guard speed != 0 else { return }
        let step = speed * top                                // positivo: se ve más abajo del contenido
        let limit = max(0, doc.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        let before = origin.y
        origin.y = min(limit, max(0, origin.y + (doc.isFlipped ? step : -step)))
        guard origin.y != before else { return }
        clip.setBoundsOrigin(origin)
        scroll.reflectScrolledClipView(clip)
        moved?(doc.isFlipped ? origin.y - before : before - origin.y)
    }
}

/// Lo que se lleva en la mano al arrastrar: una etiqueta que sigue al puntero. Va aparte para que mover el ratón
/// solo repinte la etiqueta, no la página entera.
final class BlockGhost: ObservableObject {
    static let shared = BlockGhost()
    /// Dónde va el puntero, en la ventana (para pintar la etiqueta).
    @Published var point: CGPoint?
    /// Lo mismo, en el espacio de los bloques de la página (para saber sobre cuál está).
    var local: CGPoint?
    /// Dónde empieza el espacio de los bloques dentro de la ventana.
    var origin: CGPoint = .zero
    /// Qué pasará al soltar, cuando no es evidente (sobre la barra lateral).
    @Published var hint: String?
    var label = ""
    var symbol = "square.on.square"
}

struct BlockGhostView: View {
    @ObservedObject private var ghost = BlockGhost.shared

    var body: some View {
        if let p = ghost.point {
            GeometryReader { geo in
            VStack(alignment: .leading, spacing: 2) {
                Label(ghost.label, systemImage: ghost.symbol)
                if let hint = ghost.hint { Text(hint).font(.caption).foregroundStyle(Theme.green) }
            }
                .font(.callout.weight(.medium)).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.green.opacity(0.7), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                .fixedSize()
                .offset(x: p.x - geo.frame(in: .global).minX + 12, y: p.y - geo.frame(in: .global).minY + 10)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Dónde está cada bloque que se puede arrastrar, para saber sobre cuál se suelta otro.
struct BlockFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Lo que un bloque necesita para dejarse arrastrar.
struct BlockDrag {
    let changed: (String, DragGesture.Value) -> Void
    /// Lo mismo, para lo que se arrastra desde una vista que no es de SwiftUI (la cabecera de un calendario en blanco):
    /// el punto, en el espacio de los bloques.
    var moved: ((String, CGPoint) -> Void)? = nil
    let ended: (String) -> Void
}

private struct BlockDragKey: EnvironmentKey { static let defaultValue: BlockDrag? = nil }
private struct BlockDragIdKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var blockDrag: BlockDrag? {
        get { self[BlockDragKey.self] }
        set { self[BlockDragKey.self] = newValue }
    }
    /// El identificador con el que se arrastra el bloque que contiene esta vista.
    var blockDragId: String? {
        get { self[BlockDragIdKey.self] }
        set { self[BlockDragIdKey.self] = newValue }
    }
}
