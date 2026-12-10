import SwiftUI
import UniformTypeIdentifiers
import AppKit

// MARK: - Barra de formato

/// La barrita que aparece encima del texto seleccionado: negrita, cursiva, títulos…
final class FormatBar: NSPanel {
    enum Kind: Int { case bold, italic, strike, code, h1, h2, h3, text, list, task, quote, link }

    static let shared = FormatBar()
    private(set) weak var owner: MarkdownTextView?
    /// Cuando la barra sirve a la celda de una tabla: quién la ha pedido y qué hacer con cada botón.
    private(set) weak var cellOwner: AnyObject?
    private var cellAction: ((Kind) -> Void)?
    private let buttons = NSStackView()

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false

        let stack = buttons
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
        button("Enlace", .link, font: .systemFont(ofSize: 12), help: "Poner, cambiar o quitar un enlace (⌘K)")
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
        if let cellAction { cellAction(kind) } else { owner?.applyFormat(kind) }
    }

    /// En una celda solo caben negrita y cursiva: el resto de botones (títulos, listas…) se esconden.
    private func limit(toCell: Bool) {
        for (index, view) in buttons.arrangedSubviews.enumerated() { view.isHidden = toCell && index > 1 }
    }

    /// `rect`: la primera línea de la selección, en coordenadas de pantalla.
    func show(for view: MarkdownTextView, at rect: NSRect) {
        guard let host = view.window else { return }
        owner = view
        cellOwner = nil
        cellAction = nil
        limit(toCell: false)
        place(in: host, at: rect)
    }

    /// La misma barra, reducida, para el texto seleccionado dentro de una celda de tabla.
    func show(forCell cell: AnyObject, in host: NSWindow, at rect: NSRect, action: @escaping (Kind) -> Void) {
        owner = nil
        cellOwner = cell
        cellAction = action
        limit(toCell: true)
        place(in: host, at: rect)
    }

    private func place(in host: NSWindow, at rect: NSRect) {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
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
        cellOwner = nil
        cellAction = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}
