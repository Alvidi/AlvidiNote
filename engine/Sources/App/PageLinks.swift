import SwiftUI
import AppKit

// MARK: - Enlaces a páginas dentro del texto

/// Un enlace a otra página dentro del texto, como las menciones «@» de Notion.
/// En el archivo es un enlace Markdown de siempre, «[Título](id.md)». Todas las páginas están en la misma carpeta, así
/// que el enlace lleva al archivo de la otra página también fuera de la app (en cualquier visor de Markdown), y un
/// asistente que lee el texto sabe a qué página apunta: el id es el nombre de su archivo.
enum PageRef {
    /// «[texto](id.md)»: grupo 1, el texto; grupo 2, el id.
    static let pattern = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]\n]+)\]\(([A-Za-z0-9_-]{4,64})\.md\)"#)
    /// Dentro del editor, un enlace a página lleva esta dirección: así, al pulsarlo, se sabe que no es una web.
    static let scheme = "alvidinote-pagina"

    /// El id de la página si lo que va entre paréntesis de un enlace («id.md») es una página.
    static func id(fromTarget target: String) -> String? {
        guard target.hasSuffix(".md") else { return nil }
        let id = String(target.dropLast(3))
        return id.range(of: #"^[A-Za-z0-9_-]{4,64}$"#, options: .regularExpression) != nil ? id : nil
    }

    static func url(_ id: String) -> URL? { URL(string: scheme + ":" + id) }

    /// El id de la página de un enlace pulsado en el editor (nil si es una web u otra cosa).
    static func id(fromLink link: Any) -> String? {
        guard let url = (link as? URL) ?? (link as? String).flatMap({ URL(string: $0) }), url.scheme == scheme else { return nil }
        let rest = String(url.absoluteString.dropFirst(scheme.count + 1))
        return rest.isEmpty ? nil : rest
    }

    /// El texto que se ve del enlace: el título de la página, sin corchetes (romperían el Markdown) ni saltos de línea.
    static func label(_ title: String) -> String {
        let t = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? "Sin título" : t).replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    static func markdown(title: String, id: String) -> String { "[\(label(title))](\(id).md)" }

    /// Las páginas a las que lleva un texto.
    static func targets(in md: String) -> Set<String> {
        guard md.contains(".md)") else { return [] }
        let ns = md as NSString
        var out = Set<String>()
        for m in pattern.matches(in: md, range: NSRange(location: 0, length: ns.length)) { out.insert(ns.substring(with: m.range(at: 2))) }
        return out
    }

    /// Una página ha cambiado de nombre: los enlaces a ella que decían el nombre de antes pasan a decir el nuevo.
    /// Los que llevan otro texto puesto a mano se quedan como están.
    static func retitle(_ md: String, id: String, from old: String, to new: String) -> String {
        let before = markdown(title: old, id: id), after = markdown(title: new, id: id)
        guard before != after, md.contains(before) else { return md }
        return md.replacingOccurrences(of: before, with: after)
    }
}

extension Store {
    /// Lo que enlaza cada página, recordado por su fecha de cambio: para el conector, que lo pregunta al leer una página.
    private static var linkMemo: [String: (updated: String, targets: Set<String>)] = [:]

    /// Las páginas (sin archivar) que tienen en su texto un enlace a `id`.
    func pagesLinking(to id: String) -> [PageMeta] {
        var out: [PageMeta] = []
        for meta in list() where meta.id != id && !meta.archived && !meta.isWhiteboard {
            var targets = Store.linkMemo[meta.id].flatMap { $0.updated == meta.updated ? $0.targets : nil }
            if targets == nil {
                let found = (try? get(meta.id)).map { PageRef.targets(in: $0.content) } ?? []
                Store.linkMemo[meta.id] = (meta.updated, found)
                targets = found
            }
            if targets?.contains(id) == true { out.append(meta) }
        }
        return out.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }
}

// MARK: - Quién enlaza a quién

/// Lee los enlaces de todas las páginas en segundo plano. Solo vuelve a leer los archivos que han cambiado.
/// Se usa únicamente desde su propia cola.
private final class LinkScanner: @unchecked Sendable {
    private var dir: URL?
    private var seen: [String: (mtime: Date, targets: Set<String>)] = [:]

    /// Para cada página, las que la enlazan.
    func scan(_ folder: URL) -> [String: Set<String>] {
        if dir != folder { dir = folder; seen = [:] }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [])) ?? []
        var alive = Set<String>()
        for url in files where url.pathExtension == "md" {
            let id = url.deletingPathExtension().lastPathComponent
            alive.insert(id)
            let mtime = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            if let hit = seen[id], hit.mtime == mtime { continue }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            seen[id] = (mtime, PageRef.targets(in: raw))
        }
        for id in Array(seen.keys) where !alive.contains(id) { seen[id] = nil }
        var incoming: [String: Set<String>] = [:]
        for (source, entry) in seen {
            for target in entry.targets where target != source { incoming[target, default: []].insert(source) }
        }
        return incoming
    }
}

/// Los enlaces entre páginas: quién enlaza a quién («Enlazan aquí»), abrir la página de un enlace y poner al día
/// el texto de los enlaces cuando una página cambia de nombre.
@MainActor
final class PageLinks: ObservableObject {
    static let shared = PageLinks()

    /// Para cada página, las que tienen un enlace a ella en su texto. Se rehace en segundo plano: abrir una página
    /// solo mira aquí, no lee nada.
    @Published private(set) var incoming: [String: Set<String>] = [:]
    private(set) weak var model: AppModel?
    private let scanner = LinkScanner()
    private let queue = DispatchQueue(label: "alvidinote.enlaces", qos: .utility)
    private var scanning = false
    private var again = false
    private var soon: DispatchWorkItem?
    /// Páginas que han cambiado de nombre hace nada: su id y el nombre que tenían antes de empezar a cambiarlo.
    private var renamed: [String: String] = [:]
    private var renameWork: DispatchWorkItem?

    /// La lista de páginas ha cambiado en el disco (`old`, cómo era antes). Se apuntan los títulos cambiados y se
    /// vuelven a leer, en segundo plano, los archivos tocados.
    func pagesChanged(_ model: AppModel, old: [String: PageMeta], new: [PageMeta]) {
        self.model = model
        if !old.isEmpty {
            for meta in new {
                guard let before = old[meta.id], before.title != meta.title, renamed[meta.id] == nil else { continue }
                renamed[meta.id] = before.title
            }
            if !renamed.isEmpty {
                // Se espera a que se deje de escribir el título: si no, cada letra cambiaría las páginas que lo enlazan.
                renameWork?.cancel()
                let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.applyRenames() } }
                renameWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            }
        }
        soon?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.scan() } }
        soon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func scan() {
        guard let dir = model?.store?.pagesDir else { return }
        if scanning { again = true; return }
        scanning = true
        let scanner = self.scanner
        let begun = CACurrentMediaTime()
        queue.async {
            let found = scanner.scan(dir)
            let took = CACurrentMediaTime() - begun
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scanning = false
                if self.incoming != found {
                    if self.incoming.isEmpty, took > 0.05 { Journal.log("Enlaces: leídos los enlaces entre páginas en \(Int(took * 1000)) ms") }
                    self.incoming = found
                }
                if self.again { self.again = false; self.scan() }
            }
        }
    }

    /// Las páginas que enlazan a `id` y se ven (sin archivar), por orden alfabético.
    func sources(of id: String) -> [PageMeta] {
        guard let model, let ids = incoming[id], !ids.isEmpty else { return [] }
        return ids.compactMap { model.byId[$0] }
            .filter { !model.isHidden($0.id) }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    /// Abre la página de un enlace (con ⌘, en una pestaña nueva).
    func open(_ id: String) {
        guard let model else { return }
        guard model.byId[id] != nil else { NSSound.beep(); return }
        Journal.log("Texto: abre una página enlazada")
        if NSEvent.modifierFlags.contains(.command) { model.newTab(.page(id)) } else { model.route = .page(id) }
    }

    /// Pone al día el texto de los enlaces a las páginas que han cambiado de nombre.
    private func applyRenames() {
        renameWork = nil
        let work = renamed
        renamed = [:]
        guard let model, let store = model.store else { return }
        var pages = 0
        for (id, oldTitle) in work {
            guard let now = model.byId[id], PageRef.label(oldTitle) != PageRef.label(now.title) else { continue }
            for source in incoming[id] ?? [] where source != id {
                guard let page = try? store.get(source), page.brokenHeader == nil,
                      PageRef.retitle(page.content, id: id, from: oldTitle, to: now.title) != page.content else { continue }
                do {
                    try store.update(source) { $0.content = PageRef.retitle($0.content, id: id, from: oldTitle, to: now.title) }
                    pages += 1
                } catch {
                    Journal.log("Enlaces: no se pudo poner al día el nombre en [\(source)]: \(error.localizedDescription)")
                }
            }
        }
        if pages > 0 {
            let which = pages == 1 ? "1 página que la enlaza" : "\(pages) páginas que la enlazan"
            Journal.log("Enlaces: una página ha cambiado de nombre; puesto al día en " + which)
        }
    }
}

// MARK: - «Enlazan aquí»

/// Debajo del título: cuántas páginas enlazan a esta, y al pulsar, cuáles (como los «backlinks» de Notion).
/// Si ninguna la enlaza, no ocupa nada. No lee archivos: solo mira lo que `PageLinks` ya sabe.
struct Backlinks: View {
    let id: String
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var links: PageLinks
    @AppStorage("enlazanAquiAbierto") private var open = false

    init(id: String) {
        self.id = id
        _links = ObservedObject(wrappedValue: PageLinks.shared)
    }

    var body: some View {
        let sources = links.sources(of: id)
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Button { open.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 11))
                        Text(sources.count == 1 ? "1 página enlaza aquí" : "\(sources.count) páginas enlazan aquí")
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Esconder las páginas que enlazan aquí" : "Ver qué páginas enlazan aquí")
                if open {
                    ForEach(sources) { meta in
                        Button { PageLinks.shared.open(meta.id) } label: {
                            HStack(spacing: 6) {
                                PageIcon(meta: meta, size: 13).frame(width: 18)
                                Text(meta.displayTitle).lineLimit(1)
                                let path = model.path(of: meta.id).map(\.displayTitle).joined(separator: " / ")
                                if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head) }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 16)
                    }
                }
            }
            .padding(.bottom, 4)
        }
    }
}

// MARK: - Menú «@»

/// Lo que enseña el menú «@»: las páginas que encajan con lo escrito y cuál está marcada.
final class PagePickerState: ObservableObject {
    @Published var items: [PageMeta] = []
    @Published var paths: [String: String] = [:]
    @Published var selected = 0
    var choose: (Int) -> Void = { _ in }
}

struct PagePickerList: View {
    @ObservedObject var state: PagePickerState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Enlazar a una página")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: PagePicker.headHeight, alignment: .bottomLeading)
                .padding(.bottom, 2)
            if state.items.isEmpty {
                Text("Ninguna página se llama así").foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .frame(height: PagePicker.rowHeight, alignment: .leading)
            }
            ForEach(Array(state.items.enumerated()), id: \.element.id) { i, meta in
                HStack(spacing: 7) {
                    PageIcon(meta: meta, size: 14).frame(width: 18)
                    Text(meta.displayTitle).lineLimit(1).layoutPriority(1)
                    if let path = state.paths[meta.id], !path.isEmpty {
                        Text(path).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: PagePicker.rowHeight)
                .background(RoundedRectangle(cornerRadius: 5).fill(i == state.selected ? Color.primary.opacity(0.09) : Color.clear))
                .contentShape(Rectangle())
                .padding(.horizontal, 4)
                .onHover { if $0 { state.selected = i } }
                .onTapGesture { state.choose(i) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// El menú responde al primer clic aunque la ventana de la app no esté pendiente de él.
final class PagePickerHost: NSHostingView<PagePickerList> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// El menú que sale al escribir «@» (o «[[»), como en Notion: busca páginas por su nombre mientras se sigue
/// escribiendo y, al elegir una, pone en su lugar un enlace a ella. ↑↓ mueven, Intro o Tab eligen, Esc lo cierra
/// (lo escrito se queda como texto).
final class PagePicker: NSPanel {
    static let shared = PagePicker()
    static let width: CGFloat = 360
    static let rowHeight: CGFloat = 28
    static let headHeight: CGFloat = 24
    static let most = 8

    private(set) weak var owner: MarkdownTextView?
    /// Dónde está, en el texto, lo que lo ha abierto («@» o «[[»).
    private var start = 0
    private var opener = "@"
    private var here: String?
    private let state = PagePickerState()
    /// Las páginas donde buscar, con su nombre ya preparado para comparar (se hace una vez al abrir, no a cada letra).
    private var pool: [(meta: PageMeta, name: String)] = []
    private var lastQuery: String?

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        contentView = PagePickerHost(rootView: PagePickerList(state: state))
        state.choose = { [weak self] i in self?.choose(i) }
    }

    // El cursor se queda en el texto: el menú nunca se lleva el teclado.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isOpen: Bool { owner != nil && isVisible }

    /// Se acaba de escribir `text` en `tv`. Una «@» suelta (no pegada a una palabra, como en un correo) o «[[» abren el menú.
    /// Vale también si llega al final de un trozo entero (dictado, o escrito por accesibilidad).
    func typed(_ text: Any, in tv: MarkdownTextView) {
        guard let s = text as? String, s.hasSuffix("@") || s.hasSuffix("["), tv.isEditable, tv.window != nil, !tv.hasMarkedText() else { return }
        let ns = tv.string as NSString
        let sel = tv.selectedRange()
        guard sel.length == 0, sel.location >= 1, sel.location <= ns.length, ns.character(at: sel.location - 1) == s.utf16.last else { return }
        if s.hasSuffix("@") {
            if sel.location >= 2, let prev = UnicodeScalar(ns.character(at: sel.location - 2)), CharacterSet.alphanumerics.contains(prev) { return }
            open(in: tv, at: sel.location - 1, opener: "@")
        } else {
            guard sel.location >= 2, ns.substring(with: NSRange(location: sel.location - 2, length: 2)) == "[[" else { return }
            open(in: tv, at: sel.location - 2, opener: "[[")
        }
    }

    private func open(in tv: MarkdownTextView, at location: Int, opener: String) {
        guard let model = PageLinks.shared.model else { return }
        here = nil
        if case .page(let id)? = model.route { here = id }
        var list: [(meta: PageMeta, name: String)] = []
        for m in model.pages where m.id != here && !model.isHidden(m.id) { list.append((meta: m, name: norm(m.displayTitle))) }
        pool = list
        owner = tv
        start = location
        self.opener = opener
        lastQuery = nil
        Journal.log("Texto: «\(opener)» abre el menú para enlazar una página")
        refresh(query: "")
    }

    /// El texto o el cursor han cambiado: el menú sigue lo escrito detrás de la «@», o se cierra si ya no viene a cuento.
    func follow(_ tv: MarkdownTextView) {
        guard owner === tv else { return }
        let ns = tv.string as NSString
        let sel = tv.selectedRange()
        let n = (opener as NSString).length
        guard sel.length == 0, start + n <= ns.length, sel.location >= start + n, sel.location <= ns.length,
              ns.substring(with: NSRange(location: start, length: n)) == opener else { hide(); return }
        let query = ns.substring(with: NSRange(location: start + n, length: sel.location - start - n))
        if query.contains("\n") || query.count > 60 { hide(); return }
        // Como en Notion: si nada encaja y se empieza otra palabra, lo escrito era texto normal y el menú se va.
        if state.items.isEmpty, query.hasSuffix(" "), let last = lastQuery, query.hasPrefix(last), query != last { hide(); return }
        refresh(query: query)
    }

    private func refresh(query: String) {
        guard let model = PageLinks.shared.model else { hide(); return }
        if query != lastQuery {
            lastQuery = query
            let q = norm(query.trimmingCharacters(in: .whitespaces))
            var found: [PageMeta] = []
            if q.isEmpty {
                // Sin escribir nada: lo último que se ha tocado.
                for m in model.recentPages where m.id != here {
                    found.append(m)
                    if found.count == Self.most { break }
                }
            } else {
                let words = q.split(separator: " ").map(String.init)
                var scored: [(meta: PageMeta, score: Int)] = []
                for (meta, name) in pool {
                    let score: Int
                    if name.hasPrefix(q) { score = 4 }
                    else if name.contains(" " + q) { score = 3 }
                    else if name.contains(q) { score = 2 }
                    else if words.count > 1, words.allSatisfy({ name.contains($0) }) { score = 1 }
                    else { continue }
                    scored.append((meta, score))
                }
                scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.meta.updated > $1.meta.updated }
                found = scored.prefix(Self.most).map { $0.meta }
            }
            state.items = found
            var paths: [String: String] = [:]
            for m in found { paths[m.id] = model.path(of: m.id).map(\.displayTitle).joined(separator: " / ") }
            state.paths = paths
            state.selected = 0
        }
        place()
    }

    private func place() {
        guard let tv = owner, let host = tv.window else { hide(); return }
        let n = (opener as NSString).length
        let caret = tv.firstRect(forCharacterRange: NSRange(location: start, length: n), actualRange: nil)
        let size = NSSize(width: Self.width, height: Self.headHeight + 2 + CGFloat(max(1, state.items.count)) * Self.rowHeight + 6)
        let area = (host.screen ?? NSScreen.main)?.visibleFrame ?? host.frame
        var origin = NSPoint(x: caret.minX - 8, y: caret.minY - size.height - 6)
        if origin.y < area.minY + 4 { origin.y = caret.maxY + 6 }
        origin.x = min(max(origin.x, area.minX + 4), area.maxX - size.width - 4)
        setFrame(NSRect(origin: origin, size: size), display: true)
        invalidateShadow()
        if parent !== host {
            parent?.removeChildWindow(self)
            host.addChildWindow(self, ordered: .above)
        }
        if !isVisible { orderFront(nil) }
    }

    /// Las teclas que el menú se queda mientras está abierto. Devuelve si la ha usado.
    func handleKey(_ event: NSEvent, in tv: MarkdownTextView) -> Bool {
        guard owner === tv, isVisible else { return false }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let count = state.items.count
        switch event.keyCode {
        case 125: // ↓
            if count > 0 { state.selected = (state.selected + 1) % count }
            return true
        case 126: // ↑
            if count > 0 { state.selected = (state.selected - 1 + count) % count }
            return true
        case 36, 76, 48: // Intro, Intro del teclado numérico, Tab
            guard count > 0 else { hide(); return false }
            choose(state.selected)
            return true
        case 53: // Esc: se cierra y lo escrito se queda como texto.
            hide()
            return true
        default:
            return false
        }
    }

    /// Pone el enlace a la página elegida en lugar de la «@» y lo escrito detrás.
    private func choose(_ index: Int) {
        guard let tv = owner, state.items.indices.contains(index) else { hide(); return }
        let meta = state.items[index]
        let ns = tv.string as NSString
        let n = (opener as NSString).length
        let end = min(tv.selectedRange().location, ns.length)
        guard start + n <= end, ns.substring(with: NSRange(location: start, length: n)) == opener else { hide(); return }
        let range = NSRange(location: start, length: end - start)
        var link = PageRef.markdown(title: meta.title, id: meta.id)
        // Detrás, un espacio para seguir escribiendo (si no hay ya uno).
        if end >= ns.length || !(UnicodeScalar(ns.character(at: end)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false) { link += " " }
        hide()
        Journal.log("Texto: enlaza una página desde el menú «@»")
        guard tv.shouldChangeText(in: range, replacementString: link) else { return }
        tv.textStorage?.replaceCharacters(in: range, with: link)
        tv.didChangeText()
        tv.setSelectedRange(NSRange(location: range.location + (link as NSString).length, length: 0))
    }

    func hide() {
        owner = nil
        pool = []
        lastQuery = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    /// Se cierra si es de `tv` (el texto pierde el cursor, se desplaza o se va de la ventana).
    func hide(ifOwner tv: MarkdownTextView) { if owner === tv { hide() } }
}
