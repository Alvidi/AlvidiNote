import SwiftUI
import AppKit

/// Colores sacados del logo: verde pizarra, amarillo libro y rojo marcapáginas.
enum Theme {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
    static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    static let greenNS = dynamic(light: hex(0x2A5C4B), dark: hex(0x7CC4A6))
    static let yellowNS = hex(0xECAE2B)
    static let redNS = hex(0xD8643F)
    static let green = Color(nsColor: greenNS)
    static let yellow = Color(nsColor: yellowNS)
    static let red = Color(nsColor: redNS)

    static func option(_ name: String) -> Color {
        switch name {
        case "brown": return .brown
        case "orange": return .orange
        case "yellow": return Color(nsColor: dynamic(light: hex(0xB07D00), dark: hex(0xF2C94C)))
        case "green": return .green
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "red": return .red
        default: return .secondary
        }
    }
}

struct OptionChip: View {
    let name: String
    let color: String
    var body: some View {
        Text(name)
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .foregroundStyle(Theme.option(color))
            .background(Theme.option(color).opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct PageIcon: View {
    let meta: PageMeta
    var size: CGFloat = 14
    /// Carpeta de adjuntos del cuaderno abierto (la pone la app al abrirlo).
    static var filesDir: URL?
    private static var cache: [String: NSImage] = [:]

    /// Una imagen de adjuntos, leída una sola vez.
    static func image(named name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let url = filesDir?.appendingPathComponent(name), let image = NSImage(contentsOf: url), image.isValid else { return nil }
        cache[name] = image
        return image
    }

    var body: some View {
        if let file = meta.iconFile, let image = PageIcon.image(named: file) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                .frame(width: size + 3, height: size + 3)
                .clipShape(RoundedRectangle(cornerRadius: max(2, size / 5)))
        } else if let icon = meta.emoji {
            Text(icon).font(.system(size: size))
        } else {
            Image(systemName: meta.isDatabase ? "tablecells" : "doc.text")
                .font(.system(size: size - 1))
                .foregroundStyle(.secondary)
        }
    }
}

/// Rejilla que reparte sus piezas en columnas iguales según el ancho, como `LazyVGrid(.adaptive)`, pero
/// montándolas todas de una vez. En Inicio hay pocas piezas por bloque, y montarlas al vuelo mientras
/// se desliza es lo que daba tirones.
struct AdaptiveGrid: Layout {
    var minimum: CGFloat
    var maximum: CGFloat = .infinity
    var spacing: CGFloat = 12
    /// Cada pieza va a la columna que menos ocupa, sin dejar huecos debajo de las piezas cortas.
    var masonry = false

    private func cellWidth(in width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return minimum }
        let count = max(1, Int((width + spacing) / (minimum + spacing)))
        return min(maximum, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// Dónde va cada pieza (en una pasada): columnas iguales, y cada fila tan alta como su pieza más alta.
    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let cell = cellWidth(in: width)
        let perRow = max(1, Int((width + spacing) / (cell + spacing) + 0.001))
        var frames: [CGRect] = []
        if masonry {
            var columns = [CGFloat](repeating: 0, count: perRow)
            for subview in subviews {
                let size = subview.sizeThatFits(ProposedViewSize(width: cell, height: nil))
                // La columna más corta; a igualdad, la de más a la izquierda.
                let c = columns.indices.min { columns[$0] < columns[$1] - 0.5 } ?? 0
                frames.append(CGRect(x: CGFloat(c) * (cell + spacing), y: columns[c], width: cell, height: size.height))
                columns[c] += size.height + spacing
            }
            return (frames, max(0, (columns.max() ?? 0) - spacing))
        }
        var y: CGFloat = 0
        var index = 0
        while index < subviews.count {
            let row = Array(subviews[index..<min(index + perRow, subviews.count)])
            let sizes = row.map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)) }
            let rowHeight = sizes.map(\.height).max() ?? 0
            for (i, size) in sizes.enumerated() {
                frames.append(CGRect(x: CGFloat(i) * (cell + spacing), y: y, width: cell, height: size.height))
            }
            y += rowHeight + spacing
            index += perRow
        }
        return (frames, max(0, y - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Sin ancho propuesto (o infinito), todas en una fila a su ancho mínimo.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(minimum, CGFloat(subviews.count) * (minimum + spacing) - spacing)
        return CGSize(width: width, height: arrange(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

private let relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "es_ES")
    f.unitsStyle = .short
    return f
}()

func relativeDate(_ iso: String) -> String {
    guard let d = parseISO(iso) else { return "" }
    if Date().timeIntervalSince(d) < 60 { return "ahora" }
    return relativeFormatter.localizedString(for: d, relativeTo: Date())
}


/// Los colores con los que se puede marcar una página en la barra lateral.
enum PageTint {
    static let names: [(String, String)] = [("red", "Rojo"), ("orange", "Naranja"), ("yellow", "Amarillo"), ("green", "Verde"),
                                            ("blue", "Azul"), ("purple", "Morado"), ("pink", "Rosa"), ("brown", "Marrón"), ("gray", "Gris")]
    static func color(_ name: String?) -> Color? {
        switch name {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return Theme.green
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "brown": return .brown
        case "gray": return .gray
        default: return nil
        }
    }
}
