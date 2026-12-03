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

func relativeDate(_ iso: String) -> String {
    guard let d = parseISO(iso) else { return "" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "es_ES")
    f.unitsStyle = .short
    if Date().timeIntervalSince(d) < 60 { return "ahora" }
    return f.localizedString(for: d, relativeTo: Date())
}
