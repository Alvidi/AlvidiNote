import SwiftUI
import AppKit

// MARK: - Pizarra: una página para dibujar a mano con el ratón, el trackpad o una tableta

/// Un trazo: su color (por nombre), su grosor y los puntos por los que pasa.
struct BoardStroke: Equatable {
    var color: String
    var width: CGFloat
    var points: [CGPoint]
}

/// Los trazos se guardan como texto en la página, una línea por trazo: «color;grosor;x,y x,y …».
enum BoardFormat {
    static func parse(_ text: String) -> [BoardStroke] {
        var strokes: [BoardStroke] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ";", maxSplits: 2).map(String.init)
            guard parts.count == 3, let width = Double(parts[1]) else { continue }
            var points: [CGPoint] = []
            for pair in parts[2].split(separator: " ") {
                let xy = pair.split(separator: ",")
                if xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) { points.append(CGPoint(x: x, y: y)) }
            }
            if !points.isEmpty { strokes.append(BoardStroke(color: parts[0], width: CGFloat(width), points: points)) }
        }
        return strokes
    }

    static func serialize(_ strokes: [BoardStroke]) -> String {
        strokes.map { stroke in
            let points = stroke.points.map { String(format: "%.1f,%.1f", $0.x, $0.y) }.joined(separator: " ")
            return "\(stroke.color);\(Int(stroke.width));\(points)"
        }.joined(separator: "\n")
    }
}

enum BoardPalette {
    /// «tinta» es blanco en modo oscuro y negro en modo claro, para que siempre se lea.
    static let names = ["tinta", "rojo", "naranja", "amarillo", "verde", "azul", "morado"]
    static func color(_ name: String) -> NSColor {
        switch name {
        case "rojo": return .systemRed
        case "naranja": return .systemOrange
        case "amarillo": return .systemYellow
        case "verde": return .systemGreen
        case "azul": return .systemBlue
        case "morado": return .systemPurple
        default: return .labelColor
        }
    }
}

/// Qué herramienta está cogida. La comparten la barra de botones y el lienzo.
final class BoardTools: ObservableObject {
    @Published var color = "tinta"
    @Published var width: CGFloat = 3
    @Published var erasing = false
    @Published var canUndo = false
    @Published var isEmpty = true
    weak var canvas: BoardCanvas?
}

/// El lienzo. Va en AppKit para que el trazo siga al puntero sin retraso.
final class BoardCanvas: NSView {
    var strokes: [BoardStroke] = [] {
        didSet {
            // El hueco que ocupa cada trazo se mide al cambiar el dibujo, no en cada repintado.
            frames = strokes.map { Self.frame(of: $0) }
            let empty = strokes.isEmpty
            DispatchQueue.main.async { [weak self] in self?.tools?.isEmpty = empty }
        }
    }
    private var frames: [NSRect] = []
    var tools: BoardTools?
    var locked = false
    /// Avisa cuando cambia el dibujo, para guardarlo.
    var onChange: (([BoardStroke]) -> Void)?
    private var current: BoardStroke?
    private var undoStack: [[BoardStroke]] = [] { didSet { let can = !undoStack.isEmpty; DispatchQueue.main.async { [weak self] in self?.tools?.canUndo = can } } }
    private var erasedSomething = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: locked ? .arrow : .crosshair)
    }

    private func remember() {
        undoStack.append(strokes)
        if undoStack.count > 60 { undoStack.removeFirst() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        strokes = previous
        needsDisplay = true
        onChange?(strokes)
    }

    func clear() {
        guard !strokes.isEmpty else { return }
        remember()
        strokes = []
        needsDisplay = true
        onChange?(strokes)
    }

    /// Cambia el dibujo desde fuera (al abrir la página o si se restaura una versión).
    func replace(_ new: [BoardStroke]) {
        guard new != strokes, current == nil else { return }
        strokes = new
        needsDisplay = true
    }

    // Ratón

    override func mouseDown(with event: NSEvent) {
        guard !locked, let tools else { return }
        let p = convert(event.locationInWindow, from: nil)
        if tools.erasing {
            erasedSomething = false
            erase(at: p)
        } else {
            current = BoardStroke(color: tools.color, width: tools.width, points: [p])
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !locked, let tools else { return }
        let p = convert(event.locationInWindow, from: nil)
        if tools.erasing { erase(at: p); return }
        guard var stroke = current, let last = stroke.points.last else { return }
        // Los puntos pegados no aportan nada y hacen el dibujo más pesado.
        guard hypot(p.x - last.x, p.y - last.y) >= 1.2 else { return }
        stroke.points.append(p)
        current = stroke
        let pad = stroke.width + 4
        let before = stroke.points.count >= 3 ? stroke.points[stroke.points.count - 3] : last
        let dirty = NSRect(x: min(before.x, last.x, p.x), y: min(before.y, last.y, p.y),
                           width: abs(max(before.x, last.x, p.x) - min(before.x, last.x, p.x)),
                           height: abs(max(before.y, last.y, p.y) - min(before.y, last.y, p.y))).insetBy(dx: -pad, dy: -pad)
        setNeedsDisplay(dirty)
    }

    override func mouseUp(with event: NSEvent) {
        guard !locked else { return }
        if let stroke = current {
            remember()
            strokes.append(stroke)
            current = nil
            needsDisplay = true
            onChange?(strokes)
        } else if erasedSomething {
            erasedSomething = false
            onChange?(strokes)
        }
    }

    /// La goma borra trazos enteros: el que toque el puntero, desaparece.
    private func erase(at p: CGPoint) {
        let reach: CGFloat = 9
        let hit = strokes.indices.filter { i in
            strokes[i].points.contains { hypot($0.x - p.x, $0.y - p.y) <= reach + strokes[i].width / 2 }
        }
        guard !hit.isEmpty else { return }
        if !erasedSomething { remember(); erasedSomething = true }
        for i in hit.reversed() { strokes.remove(at: i) }
        needsDisplay = true
    }

    // Dibujo

    override func draw(_ dirtyRect: NSRect) {
        for (i, stroke) in strokes.enumerated() where frames[i].intersects(dirtyRect) { draw(stroke) }
        if let current { draw(current) }
    }

    private static func frame(of stroke: BoardStroke) -> NSRect {
        var minX = CGFloat.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX
        for p in stroke.points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -stroke.width - 2, dy: -stroke.width - 2)
    }

    private func draw(_ stroke: BoardStroke) {
        let color = BoardPalette.color(stroke.color)
        let points = stroke.points
        guard let first = points.first else { return }
        if points.count == 1 {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: first.x - stroke.width / 2, y: first.y - stroke.width / 2, width: stroke.width, height: stroke.width)).fill()
            return
        }
        // Curvas entre los puntos medios: el trazo sale redondeado en vez de a picos.
        let path = NSBezierPath()
        path.lineWidth = stroke.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: first)
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if i == 1 { path.line(to: mid) } else { path.curve(to: mid, controlPoint1: a, controlPoint2: a) }
        }
        if let last = points.last { path.line(to: last) }
        color.setStroke()
        path.stroke()
    }
}

private struct BoardCanvasView: NSViewRepresentable {
    @ObservedObject var doc: PageDoc
    let tools: BoardTools
    let locked: Bool

    func makeNSView(context: Context) -> BoardCanvas {
        let canvas = BoardCanvas()
        canvas.tools = tools
        canvas.strokes = BoardFormat.parse(doc.content)
        canvas.onChange = { [weak doc] strokes in doc?.setContent(BoardFormat.serialize(strokes)) }
        tools.canvas = canvas
        return canvas
    }

    func updateNSView(_ canvas: BoardCanvas, context: Context) {
        if canvas.locked != locked {
            canvas.locked = locked
            canvas.window?.invalidateCursorRects(for: canvas)
        }
        // Si la página cambia desde fuera (historial, otra ventana), se vuelve a pintar lo guardado.
        if context.coordinator.token != doc.reloadToken {
            context.coordinator.token = doc.reloadToken
            canvas.replace(BoardFormat.parse(doc.content))
        }
    }

    final class Coordinator { var token = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

/// La pizarra entera: los botones arriba y el lienzo debajo.
struct WhiteboardView: View {
    @ObservedObject var doc: PageDoc
    let locked: Bool
    @StateObject private var tools = BoardTools()
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(BoardPalette.names, id: \.self) { name in
                        let picked = !tools.erasing && tools.color == name
                        Button { tools.color = name; tools.erasing = false } label: {
                            Circle().fill(Color(nsColor: BoardPalette.color(name)))
                                .frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25)))
                                .padding(3)
                                .overlay(Circle().strokeBorder(picked ? Color.primary : Color.clear, lineWidth: 2))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(name.capitalized)
                    }
                }
                Divider().frame(height: 18)
                HStack(spacing: 4) {
                    ForEach([2.0, 4.0, 9.0], id: \.self) { width in
                        let picked = !tools.erasing && tools.width == CGFloat(width)
                        Button { tools.width = CGFloat(width); tools.erasing = false } label: {
                            Circle().fill(Color.primary).frame(width: CGFloat(width) + 3, height: CGFloat(width) + 3)
                                .frame(width: 26, height: 24)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(picked ? 0.14 : 0)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(width < 3 ? "Fino" : (width < 5 ? "Medio" : "Grueso"))
                    }
                }
                Divider().frame(height: 18)
                Button { tools.erasing.toggle() } label: {
                    Label("Goma", systemImage: "eraser")
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(tools.erasing ? 0.14 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Borra el trazo que toques")
                Spacer()
                Button { tools.canvas?.undo() } label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }
                    .disabled(!tools.canUndo)
                Button(role: .destructive) { confirmClear = true } label: { Label("Borrar todo", systemImage: "trash") }
                    .disabled(tools.isEmpty)
            }
            .disabled(locked)

            BoardCanvasView(doc: doc, tools: tools, locked: locked)
                .frame(maxWidth: .infinity)
                .frame(height: 680)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .confirmationDialog("¿Borrar todo el dibujo?", isPresented: $confirmClear) {
            Button("Borrar todo", role: .destructive) { tools.canvas?.clear() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Si te arrepientes, puedes recuperarlo con Deshacer o desde el historial de la página.")
        }
    }
}
