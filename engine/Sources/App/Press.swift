import SwiftUI
import AppKit

/// Respuesta inmediata al pulsar: la fila se oscurece en el mismo instante en que baja el dedo,
/// sin esperar a que se suelte ni a que se pinte la pantalla a la que se va.
/// Solo mira dónde se pulsa; no toca el clic ni los arrastres.
private final class PressGlowView: NSView {
    private static let live = NSHashTable<PressGlowView>.weakObjects()
    private static var monitor: Any?
    private static var downAt: NSPoint = .zero

    var radius: CGFloat = 6
    private var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        Self.live.add(self)
        Self.install()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = lit ? NSColor.labelColor.withAlphaComponent(0.10).cgColor : nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { event in
            switch event.type {
            case .leftMouseDown:
                downAt = event.locationInWindow
                for view in live.allObjects where view.window === event.window && !view.isHiddenOrHasHiddenAncestor {
                    view.lit = view.bounds.contains(view.convert(event.locationInWindow, from: nil))
                }
            case .leftMouseDragged:
                // Si se empieza a arrastrar, ya no es una pulsación.
                let p = event.locationInWindow
                if hypot(p.x - downAt.x, p.y - downAt.y) > 4 { live.allObjects.forEach { $0.lit = false } }
            default:
                live.allObjects.forEach { $0.lit = false }
            }
            return event
        }
    }
}

private struct PressGlow: NSViewRepresentable {
    let radius: CGFloat
    func makeNSView(context: Context) -> PressGlowView { let v = PressGlowView(frame: .zero); v.radius = radius; return v }
    func updateNSView(_ view: PressGlowView, context: Context) { view.radius = radius }
}

extension View {
    /// Pone debajo de la vista el fondo que se enciende al pulsarla.
    func pressGlow(_ radius: CGFloat = 6) -> some View {
        background(PressGlow(radius: radius).allowsHitTesting(false))
    }
}

// MARK: Pulsar fuera

/// Avisa cuando se pulsa en cualquier sitio de la ventana que no sea esta vista. En macOS, pulsar en un hueco vacío
/// no le quita el cursor a un campo de texto, así que «pulsar fuera para guardar» hay que detectarlo aparte.
private final class OutsideClickView: NSView {
    var action: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            if !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                // Después de que el clic llegue a su destino: así pulsar otra cosa hace las dos, guardar y esa cosa.
                let action = self.action
                DispatchQueue.main.async { action?() }
            }
            return event
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

private struct OutsideClick: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> OutsideClickView { let v = OutsideClickView(); v.action = action; return v }
    func updateNSView(_ view: OutsideClickView, context: Context) { view.action = action }
}

extension View {
    /// Ejecuta `action` al pulsar fuera de esta vista. Para dar por bueno lo que se estaba escribiendo.
    func onClickOutside(_ action: @escaping () -> Void) -> some View {
        background(OutsideClick(action: action).allowsHitTesting(false))
    }
}
