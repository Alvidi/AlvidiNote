import AppKit

/// Entrega los gestos de desplazamiento directamente a la zona que se desliza.
///
/// Por el camino normal, cada evento de desplazamiento obliga a SwiftUI a averiguar qué vista hay bajo el
/// puntero, y en pantallas con muchas piezas (Inicio, el calendario…) eso medido cuesta unos 6 ms por evento:
/// casi todo el tiempo de un fotograma a 120 Hz, y por eso se veía a trompicones. Deslizar no necesita saber
/// qué botón hay debajo: basta con saber qué zona desplazable contiene el puntero, que se averigua mirando
/// los marcos de las vistas, sin preguntar a SwiftUI. Medido así, el evento cuesta prácticamente cero.
@MainActor
final class ScrollRouter {
    static let shared = ScrollRouter()

    private var monitor: Any?
    private var moveMonitor: Any?
    /// La zona que está recibiendo el gesto en curso: todo el gesto (y su inercia) va a la misma.
    private weak var active: NSScrollView?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.route(event) ? nil : event
        }
        // En cuanto se mueve el ratón, el escudo se quita para que todo vuelva a reaccionar al puntero.
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if let self, self.shield.superview != nil {
                self.lowerShield?.cancel()
                self.shield.removeFromSuperview()
            }
            return event
        }
    }

    /// Devuelve si se ha hecho cargo del evento.
    @discardableResult
    func route(_ event: NSEvent, in given: NSWindow? = nil, at givenPoint: NSPoint? = nil) -> Bool {
        guard let window = given ?? event.window else { return false }
        let continuing = event.phase == .changed || event.phase == .ended || event.phase == .cancelled || !event.momentumPhase.isEmpty
        let target: NSScrollView?
        if continuing, let current = active, current.window === window {
            target = current
        } else {
            let vertical = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
            target = pick(in: window, at: givenPoint ?? event.locationInWindow, vertical: vertical)
            active = target
        }
        guard let target else { return false }
        target.scrollWheel(with: event)
        raiseShield(over: target, in: window)
        trackPull(target, event, in: window)
        return true
    }

    // MARK: Tirar para recargar

    private var pullArmed = false

    /// Cuánto se ha estirado la zona por encima de su tope de arriba.
    private func overscrollTop(_ scroll: NSScrollView) -> CGFloat {
        guard let doc = scroll.documentView else { return 0 }
        let bounds = scroll.contentView.bounds
        if doc.isFlipped { return -scroll.contentInsets.top - bounds.origin.y }
        return bounds.maxY - doc.frame.height - scroll.contentInsets.top
    }

    /// Lo que se lleva tirado hacia abajo en este gesto, estando arriba del todo.
    private var pullSum: CGFloat = 0
    private static let pullNeeded: CGFloat = 110

    /// Lo que los dedos han tirado hacia abajo en este gesto, cuente o no: para poder decir en el diario por qué no contó.
    private var rawPull: CGFloat = 0
    private var nearTop = false

    private func trackPull(_ scroll: NSScrollView, _ event: NSEvent, in window: NSWindow) {
        let pull = PullRefresh.shared
        // Un tirón claro hacia abajo estando arriba que no llega a recargar se apunta con su motivo (solo acciones, nada de contenido).
        switch event.phase {
        case .began: rawPull = 0; nearTop = overscrollTop(scroll) >= -40
        case .changed: if event.scrollingDeltaY > 0 { rawPull += event.scrollingDeltaY }
        case .ended:
            if nearTop, rawPull > 160, !pullArmed {
                let big = window.contentView.map { scroll.frame.height > $0.bounds.height * 0.6 && scroll.frame.width > 480 } ?? false
                let why = !pull.isActive ? "esta pantalla no tiene nada que recargar ahora"
                    : !big ? "la zona es pequeña (\(Int(scroll.frame.width))×\(Int(scroll.frame.height)))"
                    : "no estaba arriba del todo (\(Int(overscrollTop(scroll))); contado \(Int(pullSum)) de \(Int(Self.pullNeeded)))"
                Journal.log("Tirón hacia abajo que no recarga: " + why)
            }
        default: break
        }
        guard pull.isActive || pullArmed else { return }
        // Solo cuenta la zona grande de la pantalla, no un panel lateral ni un cuadro de texto.
        guard let content = window.contentView, scroll.frame.height > content.bounds.height * 0.6, scroll.frame.width > 480 else { return }
        switch event.phase {
        case .began:
            pullSum = 0
            if pullArmed { pullArmed = false; pull.armed = false }
        case .changed:
            // No depende de cuánto «rebote» la zona (que cambia de un Mac a otro): se suma lo que los dedos tiran
            // hacia abajo mientras la página está en su tope de arriba. Si se baja por la página, se empieza de cero.
            if overscrollTop(scroll) >= -2 {
                pullSum = max(0, pullSum + event.scrollingDeltaY)
            } else {
                pullSum = 0
            }
            let armed = pullSum > Self.pullNeeded
            if armed != pullArmed { pullArmed = armed; pull.armed = armed }
        case .ended:
            // Se sueltan los dedos habiendo tirado lo bastante: se recarga.
            if pullArmed {
                pullArmed = false
                pull.armed = false
                Journal.log("Tira hacia abajo para recargar")
                pull.fire()
            } else if pullSum > 25 {
                Journal.log("Tirón hacia abajo corto para recargar (\(Int(pullSum)) de \(Int(Self.pullNeeded)))")
            }
            pullSum = 0
        case .cancelled:
            pullSum = 0
            if pullArmed { pullArmed = false; pull.armed = false }
        default:
            break
        }
    }

    // MARK: Escudo

    private let shield = ScrollShield()
    private var lowerShield: DispatchWorkItem?

    /// Mientras dura el deslizamiento se pone una lámina invisible encima de la zona que se mueve.
    ///
    /// En cada fotograma, macOS pregunta qué hay bajo el puntero para decidir el cursor, y esa pregunta
    /// recorre toda la pantalla de SwiftUI varias veces (medido: unos 6 ms, casi el fotograma entero a
    /// 120 Hz). Con la lámina delante la respuesta es inmediata. Se retira en cuanto el deslizamiento para.
    private func raiseShield(over scroll: NSScrollView, in window: NSWindow) {
        guard let content = window.contentView, let frame = content.superview else { return }
        let rect = frame.convert(scroll.convert(scroll.bounds, to: nil), from: nil)
        if shield.superview !== frame {
            shield.removeFromSuperview()
            frame.addSubview(shield, positioned: .above, relativeTo: content)
        }
        if shield.frame != rect { shield.frame = rect }
        lowerShield?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.shield.removeFromSuperview() }
        lowerShield = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// La zona desplazable más interior que contiene el punto y que puede moverse en esa dirección.
    private func pick(in window: NSWindow, at point: NSPoint, vertical: Bool) -> NSScrollView? {
        guard let root = window.contentView?.superview ?? window.contentView else { return nil }
        var deepest: NSScrollView?
        var deepestLevel = -1
        func walk(_ view: NSView, _ level: Int) {
            for sub in view.subviews where !sub.isHidden && sub.convert(sub.bounds, to: nil).contains(point) {
                if let scroll = sub as? NSScrollView, level > deepestLevel { deepest = scroll; deepestLevel = level }
                walk(sub, level + 1)
            }
        }
        walk(root, 0)
        // Si la más interior no puede moverse en esa dirección (una tabla que solo va en horizontal, un cuadro
        // de texto que cabe entero…), le toca a la que la contiene.
        var candidate = deepest
        while let scroll = candidate {
            if canScroll(scroll, vertical: vertical) { return scroll }
            var parent = scroll.superview
            while let p = parent, !(p is NSScrollView) { parent = p.superview }
            candidate = parent as? NSScrollView
        }
        return nil
    }

    private func canScroll(_ scroll: NSScrollView, vertical: Bool) -> Bool {
        guard let doc = scroll.documentView else { return false }
        let visible = scroll.contentView.bounds
        if vertical { return !(scroll is PassScrollView) && doc.frame.height > visible.height + 1 }
        return doc.frame.width > visible.width + 1
    }
}

/// Lámina invisible que responde «soy yo» cuando el sistema pregunta qué hay bajo el puntero.
/// Si se hace clic mientras está puesta, se quita y deja pasar el clic a lo que había debajo.
/// Si ahora mismo se está deslizando algo (la lámina de ScrollShield está puesta).
enum ScrollState {
    static var scrolling = false
}

final class ScrollShield: NSView {
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        ScrollState.scrolling = superview != nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override var acceptsFirstResponder: Bool { false }
    /// Sin esto, la consulta del cursor se reenvía a la vista de debajo y vuelve a costar lo mismo.
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

    private func pass(_ event: NSEvent) {
        let window = self.window
        removeFromSuperview()
        window?.sendEvent(event)
    }

    override func mouseDown(with event: NSEvent) { pass(event) }
    override func rightMouseDown(with event: NSEvent) { pass(event) }
    override func otherMouseDown(with event: NSEvent) { pass(event) }
}
