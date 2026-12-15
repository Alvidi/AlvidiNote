import SwiftUI
import UniformTypeIdentifiers
import AppKit

// MARK: - Estilos

enum MarkdownStyler {
    static var bodyFont: NSFont { .systemFont(ofSize: MarkdownTextView.bodySize) }
    static var paragraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        // Las mismas proporciones que Notion: renglones holgados y aire entre párrafos, para leer cómodo.
        p.lineSpacing = 5.5
        p.paragraphSpacing = 14
        return p
    }
    static var base: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
    static let heading = rx(#"^(#{1,6}) "#)
    static let task = rx(#"^(\s*)([-*+] \[([ xX])\]) "#)
    static let bullet = rx(#"^(\s*)([-*+]) "#)
    static let number = rx(#"^(\s*)(\d+\.) "#)
    static let quote = rx(#"^(> ?)"#)
    static let divider = rx(#"^(-{3,}|\*{3,})\s*$"#)
    static let image = rx(#"^!\[([^\]]*)\]\(([^)\s]+)\)\s*$"#)
    static let bold = rx(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italic = rx(#"(?<![*\w])([*_])(?=\S)([^*_\n]+?)(?<=\S)\1(?![*\w])"#)
    static let code = rx(#"`([^`\n]+)`"#)
    static let link = rx(#"(?<!!)\[([^\]]+)\]\(([^)\s]+)\)"#)
    static let strike = rx(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    /// Un trozo de texto con color, como los resaltados de Notion: «{{blue|texto}}» (letra) o «{{blue_bg|texto}}» (fondo).
    static let inlineColor = rx(#"\{\{(gray|brown|orange|yellow|green|teal|blue|purple|pink|red)(_bg)?\|(.+?)\}\}"#)

    static func inkColor(_ name: String) -> NSColor { name == "gray" ? .secondaryLabelColor : NSColor(Theme.option(name == "teal" ? "green" : name)) }
    static func washColor(_ name: String) -> NSColor { NSColor(SimpleTable.tint(name)).withAlphaComponent(0.28) }
    /// Color de fondo de una línea: se escribe al final, «texto {blue}».
    static let tint = rx(#" ?\{(gray|brown|orange|yellow|green|teal|blue|purple|pink|red)\}[ \t]*$"#)

    struct Decorations {
        var bullets: [NSRange] = []
        var boxes: [(NSRange, Bool)] = []
        var quotes: [NSRange] = []
        var dividers: [NSRange] = []
        var tints: [(NSRange, String)] = []
        var codeBlocks: [NSRange] = []
    }

    struct Result {
        var images: [(range: NSRange, url: URL, size: CGSize)] = []
        var checkboxes: [(range: NSRange, checked: Bool)] = []
        var decor = Decorations()
    }

    static func apply(_ target: NSTextStorage, maxImageWidth: CGFloat, activeLine: NSRange?, selection: NSRange? = nil, loadImage: (String) -> (NSImage, URL)?) -> Result {
        var result = Result()
        // Se calcula el formato en una copia y luego solo se llevan al texto las líneas que han cambiado:
        // así escribir o mover el cursor no obliga a recolocar toda la página.
        let storage = NSMutableAttributedString(string: target.string)
        let ns = storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        let marker = NSColor.tertiaryLabelColor
        let mono = NSFont.monospacedSystemFont(ofSize: MarkdownTextView.bodySize - 1.5, weight: .regular)
        let codeBG = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)

        storage.beginEditing()
        storage.setAttributes(base, range: full)

        var inFence = false
        var fenceStart: Int?
        var location = 0
        while location < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            var content = lineRange
            if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
            let line = ns.substring(with: content)
            let local = NSRange(location: 0, length: (line as NSString).length)
            func abs(_ r: NSRange) -> NSRange { NSRange(location: content.location + r.location, length: r.length) }
            // Símbolos del principio de la línea que se encogen al final, cuando ya nada más les cambia la letra.
            var shrunk: [NSRange] = []
            var pictured = false
            // La línea con el cursor enseña su Markdown; las demás lo esconden.
            let raw = activeLine.map { NSIntersectionRange($0, lineRange).length > 0 || $0.location == lineRange.location } ?? false
            // Los símbolos de bloque (#, -, >) no se enseñan nunca: el título es un título, como en Notion.
            // Al principio de la línea no se pueden «anular» las letras (el sistema dejaría de tratarla como inicio de párrafo
            // y se perderían el espacio de arriba y la sangría): se encogen hasta no ocupar nada.
            func hide(_ r: NSRange, always: Bool = false) {
                guard (always || !raw) && r.length > 0 else { return }
                if always { storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear], range: abs(r)) }
                else { storage.addAttribute(.mdHide, value: true, range: abs(r)) }
            }
            func clear(_ r: NSRange, always: Bool = false) { if (always || !raw) && r.length > 0 { storage.addAttribute(.foregroundColor, value: NSColor.clear, range: abs(r)) } }
            // Los de negrita, cursiva, enlace… no se enseñan nunca, ni con el cursor encima: el texto se edita tal cual se ve,
            // como en Notion. Cada símbolo lleva apuntado a qué trozo pertenece, para que el editor sepa saltárselo y borrarlo con él.
            func hideIn(_ r: NSRange, _ span: NSRange) {
                guard r.length > 0 else { return }
                storage.addAttribute(.mdSpan, value: NSValue(range: abs(span)), range: abs(r))
                // Justo al principio de la línea los símbolos se encogen en vez de anularse: anulados, la línea dejaba de
                // contar como inicio de párrafo y se comía el hueco de la línea de arriba (una imagen quedaba debajo del texto).
                if r.location == 0 { shrunk.append(abs(r)) } else { storage.addAttribute(.mdHide, value: true, range: abs(r)) }
            }

            // Bloques de código ```
            if line.hasPrefix("```") {
                inFence.toggle()
                let opening = inFence
                if opening { fenceStart = lineRange.location }
                else if let start = fenceStart { result.decor.codeBlocks.append(NSRange(location: start, length: NSMaxRange(lineRange) - start)); fenceStart = nil }
                let edge = NSMutableParagraphStyle()
                edge.firstLineHeadIndent = 14; edge.headIndent = 14
                // La línea de arriba (con el lenguaje) y la de abajo hacen de margen interior de la caja.
                edge.paragraphSpacingBefore = opening ? 10 : 0
                edge.minimumLineHeight = opening ? 24 : 12
                edge.maximumLineHeight = opening ? 24 : 12
                edge.paragraphSpacing = opening ? 0 : 14
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
                                       .paragraphStyle: edge], range: lineRange)
                // Fuera de la línea no se ven las comillas: arriba queda solo el lenguaje (si lo hay).
                if !raw { hide(NSRange(location: 0, length: min(3, local.length)), always: true) }
                continue
            }
            if inFence {
                let body = NSMutableParagraphStyle()
                body.firstLineHeadIndent = 14; body.headIndent = 14; body.tailIndent = -14
                body.lineSpacing = 2; body.paragraphSpacing = 1
                storage.addAttributes([.font: mono, .paragraphStyle: body], range: lineRange)
                continue
            }

            let para = NSMutableParagraphStyle()
            para.setParagraphStyle(paragraph)

            if let m = tint.firstMatch(in: line, range: local) {
                result.decor.tints.append((lineRange, (line as NSString).substring(with: m.range(at: 1))))
                hide(m.range)
            }

            if let m = heading.firstMatch(in: line, range: local) {
                let level = m.range(at: 1).length
                let sizes: [CGFloat] = [30, 24, 20, 17, 16, 16]
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: sizes[level - 1], weight: level == 1 ? .bold : .semibold), range: lineRange)
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range(at: 1)))
                hide(NSRange(location: 0, length: m.range.length), always: true)
                para.paragraphSpacingBefore = level == 1 ? 34 : (level == 2 ? 26 : 18)
                // Un título vacío conserva su altura (y el cursor, su tamaño).
                para.minimumLineHeight = ceil(sizes[level - 1] * 1.22)
                para.paragraphSpacing = 10
            } else if let m = task.firstMatch(in: line, range: local) {
                let checked = (line as NSString).substring(with: m.range(at: 3)) != " "
                let boxRange = NSRange(location: m.range(at: 2).location + m.range(at: 2).length - 3, length: 3)
                result.checkboxes.append((abs(boxRange), checked))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range(at: 2)))
                storage.addAttributes([.foregroundColor: checked ? NSColor.secondaryLabelColor : Theme.greenNS,
                                       .font: NSFont.monospacedSystemFont(ofSize: MarkdownTextView.bodySize - 1, weight: .semibold)], range: abs(boxRange))
                if checked {
                    let rest = NSRange(location: m.range.length, length: local.length - m.range.length)
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: abs(rest))
                }
                hide(NSRange(location: m.range(at: 1).length, length: boxRange.location - m.range(at: 1).length), always: true)
                clear(boxRange, always: true)
                result.decor.boxes.append((abs(boxRange), checked))
                indent(para, line, m.range.length)
            } else if let m = bullet.firstMatch(in: line, range: local) ?? number.firstMatch(in: line, range: local) {
                storage.addAttributes([.foregroundColor: Theme.greenNS, .font: NSFont.systemFont(ofSize: MarkdownTextView.bodySize, weight: .bold)], range: abs(m.range(at: 2)))
                let marker2 = (line as NSString).substring(with: m.range(at: 2))
                if ["-", "*", "+"].contains(marker2) {
                    clear(m.range(at: 2), always: true)
                    result.decor.bullets.append(abs(m.range(at: 2)))
                }
                indent(para, line, m.range.length)
            } else if let m = quote.firstMatch(in: line, range: local) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
                storage.addAttribute(.foregroundColor, value: Theme.yellowNS, range: abs(m.range(at: 1)))
                clear(m.range(at: 1), always: true); result.decor.quotes.append(lineRange)
                para.firstLineHeadIndent = 4
                para.headIndent = 14
                let italicFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
                storage.addAttribute(.font, value: italicFont, range: abs(NSRange(location: m.range.length, length: local.length - m.range.length)))
            } else if divider.firstMatch(in: line, range: local) != nil {
                storage.addAttribute(.foregroundColor, value: marker, range: lineRange)
                // Una raya de guiones se ve siempre como raya, también con el cursor en ella (como en Notion).
                // La de asteriscos sí enseña sus símbolos con el cursor: «***» también empieza una negrita.
                let dashes = line.hasPrefix("-")
                if !raw || dashes { clear(local, always: true); result.decor.dividers.append(lineRange) }
            } else if let m = image.firstMatch(in: line, range: local) {
                let path = (line as NSString).substring(with: m.range(at: 2))
                storage.addAttributes([.foregroundColor: marker, .font: NSFont.systemFont(ofSize: 11)], range: lineRange)
                if let pair = loadImage(path), pair.0.size.width > 0 {
                    let img = pair.0, url = pair.1
                    // «![texto|640](…)»: la imagen se ve con ese ancho (como en Notion), sin pasar del ancho de la página.
                    // Sin ancho declarado, a su tamaño, con un tope para que una foto enorme no se coma la página.
                    let alt = (line as NSString).substring(with: m.range(at: 1))
                    let declared: CGFloat? = alt.contains("|") ? alt.split(separator: "|").last.flatMap { Double($0) }.map { CGFloat($0) } : nil
                    let size: CGSize
                    if let declared, declared >= 16 {
                        let w = min(declared, maxImageWidth)
                        size = CGSize(width: w, height: w * img.size.height / img.size.width)
                    } else {
                        let w = min(img.size.width, min(maxImageWidth, 620))
                        let h = min(w * img.size.height / img.size.width, 460)
                        size = CGSize(width: h < w * img.size.height / img.size.width ? h * img.size.width / img.size.height : w, height: h)
                    }
                    result.images.append((abs(local), url, size))
                    // De una imagen se ve la imagen, nunca su línea de texto, ni con el cursor encima. Las letras se encogen
                    // en vez de anularse: anuladas, la línea dejaba de contar como párrafo, perdía el hueco reservado para
                    // la imagen y dos imágenes seguidas se pintaban una encima de otra.
                    storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear], range: abs(local))
                    para.minimumLineHeight = 6
                    para.maximumLineHeight = 6
                    pictured = true
                    para.paragraphSpacing = size.height + 16
                }
            } else if line.hasPrefix("|") {
                storage.addAttribute(.font, value: mono, range: lineRange)
            }
            storage.addAttribute(.paragraphStyle, value: para, range: lineRange)
            // La línea de una imagen no lleva más estilos: su texto no se ve (el subrayado de enlace dejaba un puntito).
            if pictured { continue }

            // Estilos dentro de la línea
            for m in code.matches(in: line, range: local) {
                storage.addAttributes([.font: mono, .backgroundColor: codeBG], range: abs(m.range))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 1, length: 1), m.range)
            }
            for m in bold.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask), range: sub) }
                }
                let ml = m.range(at: 1).length
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: ml)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - ml, length: ml)))
                hideIn(NSRange(location: m.range.location, length: ml), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - ml, length: ml), m.range)
            }
            for m in italic.matches(in: line, range: local) {
                let r = abs(m.range)
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    if let f = value as? NSFont { storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask), range: sub) }
                }
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: m.range.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 1, length: 1), m.range)
            }
            for m in inlineColor.matches(in: line, range: local) {
                let name = (line as NSString).substring(with: m.range(at: 1))
                let inner = m.range(at: 3)
                if m.range(at: 2).location != NSNotFound {
                    storage.addAttribute(.backgroundColor, value: washColor(name), range: abs(inner))
                } else {
                    storage.addAttribute(.foregroundColor, value: inkColor(name), range: abs(inner))
                }
                let head = NSRange(location: m.range.location, length: inner.location - m.range.location)
                let tail = NSRange(location: NSMaxRange(inner), length: 2)
                storage.addAttribute(.foregroundColor, value: marker, range: abs(head))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(tail))
                hideIn(head, m.range)
                hideIn(tail, m.range)
            }
            for m in strike.matches(in: line, range: local) {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: abs(m.range))
                hideIn(NSRange(location: m.range.location, length: 2), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range) - 2, length: 2), m.range)
            }
            if let m = tint.firstMatch(in: line, range: local) {
                storage.addAttributes([.foregroundColor: marker, .font: NSFont.systemFont(ofSize: 11)], range: abs(m.range))
            }
            for m in link.matches(in: line, range: local) {
                let target = (line as NSString).substring(with: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: marker, range: abs(m.range))
                if let url = URL(string: target), url.scheme != nil {
                    storage.addAttribute(.link, value: url, range: abs(m.range(at: 1)))
                } else {
                    storage.addAttribute(.foregroundColor, value: Theme.greenNS, range: abs(m.range(at: 1)))
                }
                hideIn(NSRange(location: m.range.location, length: 1), m.range)
                hideIn(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))), m.range)
            }
            for r in shrunk {
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear], range: r)
                storage.removeAttribute(.backgroundColor, range: r)
            }
        }
        if let start = fenceStart { result.decor.codeBlocks.append(NSRange(location: start, length: ns.length - start)) }
        storage.endEditing()
        target.beginEditing()
        var at = 0
        while at < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(lineRange)
            if !storage.attributedSubstring(from: lineRange).isEqual(to: target.attributedSubstring(from: lineRange)) {
                storage.enumerateAttributes(in: lineRange) { attrs, range, _ in target.setAttributes(attrs, range: range) }
            }
        }
        target.endEditing()
        return result
    }

    private static func indent(_ para: NSMutableParagraphStyle, _ line: String, _ prefixLength: Int) {
        let prefix = String(line.prefix(prefixLength))
        let width = (prefix as NSString).size(withAttributes: [.font: bodyFont]).width
        para.headIndent = width
        para.paragraphSpacing = 7
    }
}


extension NSAttributedString.Key {
    /// Caracteres de Markdown que no se dibujan (fuera de la línea que se está editando).
    static let mdHide = NSAttributedString.Key("alvidinote.mdHide")
    /// En los símbolos de negrita, cursiva, enlace…: el trozo entero al que pertenecen (símbolos incluidos).
    static let mdSpan = NSAttributedString.Key("alvidinote.mdSpan")
}

/// Esconde los caracteres marcados con .mdHide sin quitarlos del texto: el archivo sigue siendo Markdown.
final class GlyphHider: NSObject, NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        var newProps: [NSLayoutManager.GlyphProperty] = []
        newProps.reserveCapacity(count)
        var changed = false
        for i in 0..<count {
            var p = props[i]
            let ci = charIndexes[i]
            if ci < storage.length, storage.attribute(.mdHide, at: ci, effectiveRange: nil) != nil {
                p = .null
                changed = true
            }
            newProps.append(p)
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: newProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return count
    }
}
