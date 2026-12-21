import Foundation
import AppKit

// MARK: - Mostrador de agentes: la app atiende lo que piden los agentes por MCP

/// Vigila la bandeja de peticiones (ver `AgentBridge`) y las atiende con los mismos almacenes que usa la
/// interfaz: lo que crea un agente aparece en pantalla al momento, sin recargar nada.
@MainActor
final class AgentDesk {
    static let shared = AgentDesk()
    private var watcher: DispatchSourceFileSystemObject?
    private var root: URL?
    private weak var calendar: CalendarStore?
    private weak var stickies: StickyStore?
    private weak var links: LinkStore?
    private weak var news: NewsStore?
    private weak var markets: MarketStore?
    private weak var model: AppModel?
    /// La app la ha abierto un agente porque estaba cerrada: cuando termine, se vuelve a cerrar.
    /// Si el usuario se pone a usarla mientras tanto, se queda abierta.
    private var closeWhenDone = CommandLine.arguments.contains(AgentBridge.launchFlag)
    private var closeWork: DispatchWorkItem?
    private var activeObserver: NSObjectProtocol?

    private func scheduleClose() {
        guard closeWhenDone else { return }
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.closeWhenDone, !NSApp.isActive else { return }
                NSApp.terminate(nil)
            }
        }
        closeWork = work
        // Un margen por si el agente pide varias cosas seguidas.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func start(root: URL?, calendar: CalendarStore, stickies: StickyStore, links: LinkStore, news: NewsStore, markets: MarketStore, model: AppModel) {
        self.news = news
        self.markets = markets
        self.model = model
        self.calendar = calendar
        self.stickies = stickies
        self.links = links
        if closeWhenDone, activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.closeWhenDone = false
                    self.closeWork?.cancel()
                }
            }
        }
        guard root != self.root || watcher == nil else { drain(); return }
        watcher?.cancel()
        watcher = nil
        self.root = root
        guard let root else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: AgentBridge.inbox(root), withIntermediateDirectories: true)
        try? fm.createDirectory(at: AgentBridge.outbox(root), withIntermediateDirectories: true)
        // Respuestas que nadie recogió (el agente se fue antes): fuera.
        for old in (try? fm.contentsOfDirectory(at: AgentBridge.outbox(root), includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: old) }

        let fd = open(AgentBridge.inbox(root).path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: .main)
        source.setEventHandler { [weak self] in Task { @MainActor in self?.drain() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        drain()
        scheduleClose()
    }

    private func drain() {
        guard let root else { return }
        let fm = FileManager.default
        let pending = ((try? fm.contentsOfDirectory(at: AgentBridge.inbox(root), includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da < db
            }
        for file in pending {
            guard let data = try? Data(contentsOf: file), let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = request["id"] as? String, let op = request["op"] as? String else {
                // Puede que todavía se esté escribiendo: se le da un momento. Si lleva rato sin poder leerse, sobra.
                let born = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                if Date().timeIntervalSince(born) > 30 {
                    try? fm.removeItem(at: file)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in Task { @MainActor in self?.drain() } }
                }
                continue
            }
            // Primero se retira la petición: si algo fallara a medias, no se repite al volver a abrir.
            try? fm.removeItem(at: file)
            let args = request["args"] as? [String: Any] ?? [:]
            // Inversiones y Prensa pueden tener su propio programa abierto, con cambios que esta ventana (quizá en
            // segundo plano) aún no ha visto: se recogen del disco antes de tocar nada, para no guardar encima una copia vieja.
            if op.hasPrefix("invest") { markets?.syncFromDisk() }
            if op.hasPrefix("news") { news?.syncFromDisk() }
            // Lo que necesita internet (buscar los titulares de una web, bajar una imagen) contesta cuando acaba.
            if op == "news_add" || op == "invest_search" || op == "invest_add" || (op == "attach" && ((args["path"] as? String) ?? "").hasPrefix("http")) {
                closeWork?.cancel()
                Task { @MainActor in
                    do { self.reply(id, ok: true, try await self.handleSlow(op, args)) }
                    catch { self.reply(id, ok: false, error.localizedDescription) }
                }
                continue
            }
            do { reply(id, ok: true, try handle(op, args)) }
            catch { reply(id, ok: false, error.localizedDescription) }
        }
    }

    private func reply(_ id: String, ok: Bool, _ text: String) {
        guard let root, let out = try? JSONSerialization.data(withJSONObject: ["ok": ok, "text": text]) else { return }
        try? out.write(to: AgentBridge.outbox(root).appendingPathComponent(id + ".json"), options: .atomic)
        scheduleClose()
    }

    private func saveAttachment(_ data: Data, name: String) throws -> String {
        guard let store = model?.store else { throw StoreError("El cuaderno no está abierto.") }
        guard NSImage(data: data) != nil else { throw StoreError("Eso no es una imagen que se pueda abrir.") }
        return try store.saveAttachment(data: data, name: name)
    }

    /// Inversiones: buscar un producto y apuntarlo en Seguimiento o en una cartera. Nunca cantidades de dinero:
    /// eso lo pone el usuario en la app y no se enseña a los asistentes.
    private func handleInvest(_ op: String, _ a: [String: Any]) async throws -> String {
        guard let markets else { throw StoreError("Inversiones no está disponible.") }
        let query = ((a["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw StoreError("Falta el parámetro «query».") }
        let hits = await MarketAPI.search(query)
        guard !hits.isEmpty else {
            throw StoreError("No encuentro nada llamado «\(query)». Prueba con el nombre completo de la empresa, su símbolo de bolsa (NVDA, SAN.MC) o su ISIN.")
        }
        func line(_ hit: SearchHit) -> String { "- \(hit.symbol) — \(hit.name) · \(hit.kind)" + (hit.exchange.isEmpty ? "" : " · " + hit.exchange) }
        if op == "invest_search" { return hits.map(line).joined(separator: "\n") }

        // Si ha dado el símbolo exacto, manda ese; si no, el primer resultado, y se dice cuál ha sido.
        let hit = hits.first { $0.symbol.caseInsensitiveCompare(query) == .orderedSame } ?? hits[0]
        let others = hits.filter { $0.symbol != hit.symbol }.prefix(4)
        let tail = others.isEmpty ? "" : "\nSi no era ese, quítalo con invest_remove y añádelo con su símbolo exacto. Otros resultados:\n" + others.map(line).joined(separator: "\n")
        let wanted = ((a["portfolio"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if wanted.isEmpty {
            if markets.data.watch.contains(where: { $0.symbol == hit.symbol }) { return "«\(hit.name)» (\(hit.symbol)) ya estaba en Seguimiento." }
            markets.addWatch(hit)
            return "Añadido a Seguimiento: \(hit.name) (\(hit.symbol), \(hit.kind))." + tail
        }
        func same(_ p: Portfolio) -> Bool { p.name.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if !markets.data.portfolios.contains(where: same) { markets.addPortfolio(named: wanted) }
        guard let portfolio = markets.data.portfolios.first(where: same) else { throw StoreError("No se ha podido crear la cartera «\(wanted)».") }
        if portfolio.holdings.contains(where: { $0.symbol == hit.symbol }) { return "«\(hit.name)» (\(hit.symbol)) ya estaba en la cartera «\(portfolio.name)»." }
        markets.addHolding(hit, to: portfolio.id)
        return "Añadido a la cartera «\(portfolio.name)»: \(hit.name) (\(hit.symbol), \(hit.kind)). Cuántas participaciones tiene y cuánto pagó lo apunta el usuario en la app." + tail
    }

    private func handleSlow(_ op: String, _ a: [String: Any]) async throws -> String {
        if op == "invest_search" || op == "invest_add" { return try await handleInvest(op, a) }
        if op == "news_add" {
            guard let news, let url = a["url"] as? String, !url.isEmpty else { throw StoreError("Falta el parámetro «url».") }
            if let problem = await news.add(address: url) { throw StoreError(problem) }
            var note = ""
            if let group = (a["group"] as? String)?.trimmingCharacters(in: .whitespaces), !group.isEmpty, let added = news.sources.last {
                news.setGroup(added.id, group)
                note = " En el grupo «\(group)»."
            }
            guard let added = news.sources.last else { return "Periódico añadido." + note }
            if !news.items.contains(where: { $0.source == added.name }) {
                return "Añadido «\(added.name)», PERO ahora mismo no da ningún titular: o no ha publicado nada ni hoy ni ayer (Prensa solo enseña eso), o esa web no publica noticias de una forma que AlvidiNote sepa leer. Díselo al usuario; si no sirve, quítalo con press_remove." + note
            }
            return "Periódico añadido: \(added.name). Ya sale en Prensa." + note
        }
        // Una imagen de internet: se baja y se guarda con los datos, para que no dependa de un enlace que caduca.
        guard let raw = a["path"] as? String, let url = URL(string: raw) else { throw StoreError("Falta el parámetro «path».") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 18
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw StoreError("La web ha contestado \(http.statusCode) al pedir la imagen.") }
        let name = url.lastPathComponent.isEmpty ? "imagen.png" : url.lastPathComponent
        return try saveAttachment(data, name: name.contains(".") ? name : name + ".png")
    }

    private func handle(_ op: String, _ a: [String: Any]) throws -> String {
        Journal.log("pide a la app: \(op) " + Journal.brief(a), who: "agente")
        func str(_ k: String) -> String? { (a[k] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        switch op {
        case "calendars", "events", "event_save", "event_delete":
            guard let calendar else { throw StoreError("El calendario no está disponible.") }
            switch op {
            case "calendars": return try calendar.agentCalendars()
            case "events": return try calendar.agentEvents(a)
            case "event_save": return try calendar.agentSaveEvent(a)
            default: return try calendar.agentDeleteEvent(a)
            }

        case "notes":
            let notes = stickies?.notes ?? []
            if notes.isEmpty { return "No hay notas rápidas." }
            return notes.map { "- [\($0.id)] (\($0.color)) " + $0.text.replacingOccurrences(of: "\n", with: " ⏎ ") }.joined(separator: "\n")

        case "note_add":
            guard let stickies, let text = str("text") else { throw StoreError("Falta el parámetro «text».") }
            let color = str("color").map { $0.lowercased() }
            if let color, !StickyStore.colors.contains(color) {
                throw StoreError("No existe el color «\(color)». Los que hay: " + StickyStore.colors.joined(separator: ", "))
            }
            let note = stickies.agentAdd(text: text, color: color)
            return "Nota rápida creada [\(note.id)]. Ya se ve en Inicio y en Notas rápidas."

        case "note_delete":
            guard let stickies, let id = str("id") else { throw StoreError("Falta el parámetro «id».") }
            guard stickies.notes.contains(where: { $0.id == id }) else { throw StoreError("No hay ninguna nota con ese id. Usa `notes_list` para verlas.") }
            stickies.delete(id)
            return "Nota tirada."

        case "note_update":
            guard let stickies, let id = str("id") else { throw StoreError("Falta el parámetro «id».") }
            let color = str("color").map { $0.lowercased() }
            if let color, !StickyStore.colors.contains(color) {
                throw StoreError("No existe el color «\(color)». Los que hay: " + StickyStore.colors.joined(separator: ", "))
            }
            guard a["text"] is String || color != nil else { throw StoreError("Di qué cambiar: «text», «color» o los dos.") }
            guard stickies.agentUpdate(id: id, text: a["text"] as? String, color: color) else {
                throw StoreError("No hay ninguna nota con ese id. Usa `notes_list` para verlas.")
            }
            return "Nota actualizada."

        case "invest_list":
            guard let markets else { throw StoreError("Inversiones no está disponible.") }
            func line(_ holding: Holding) -> String {
                var text = "- \(holding.name) (\(holding.symbol))"
                if let quote = markets.quote(holding.symbol) { text += " · " + Money.price(quote.price, quote.currency) }
                return text
            }
            var out: [String] = []
            out.append(markets.data.watch.isEmpty ? "Seguimiento: vacío." : "Seguimiento:")
            out += markets.data.watch.map(line)
            for portfolio in markets.data.portfolios {
                out.append(portfolio.holdings.isEmpty ? "Cartera «\(portfolio.name)»: vacía." : "Cartera «\(portfolio.name)»:")
                out += portfolio.holdings.map(line)
            }
            out.append("(Las cantidades —participaciones y dinero invertido— son privadas del usuario y no se enseñan aquí.)")
            return out.joined(separator: "\n")

        case "invest_remove":
            guard let markets, let what = str("symbol") else { throw StoreError("Falta el parámetro «symbol».") }
            func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
            // Solo por su símbolo o su nombre exactos: con un parecido se podría quitar otro producto.
            func pick(_ list: [Holding]) -> Holding? {
                list.first { fold($0.symbol) == fold(what) } ?? list.first { fold($0.name) == fold(what) }
            }
            let wanted = (str("portfolio") ?? "").trimmingCharacters(in: .whitespaces)
            if wanted.isEmpty {
                guard let found = pick(markets.data.watch) else { throw StoreError("No hay nada llamado «\(what)» en Seguimiento (ver invest_list).") }
                markets.removeWatch(found.id)
                return "Quitado de Seguimiento: \(found.name) (\(found.symbol))."
            }
            guard let portfolio = markets.data.portfolios.first(where: { fold($0.name) == fold(wanted) }) else {
                throw StoreError("No hay ninguna cartera llamada «\(wanted)» (ver invest_list).")
            }
            guard let found = pick(portfolio.holdings) else { throw StoreError("No hay nada llamado «\(what)» en la cartera «\(portfolio.name)». Usa el símbolo o el nombre exactos que da invest_list.") }
            // Las cantidades son del usuario: un asistente no las borra. Si el producto tiene alguna apuntada, lo quita él en la app.
            if found.units != nil || found.invested != nil {
                throw StoreError("«\(found.name)» tiene cantidades apuntadas en la cartera «\(portfolio.name)». Desde aquí no se quita para no borrarlas: díselo al usuario, que lo puede quitar él en Inversiones.")
            }
            markets.removeHolding(found.id, from: portfolio.id)
            return "Quitado de la cartera «\(portfolio.name)»: \(found.name) (\(found.symbol))."

        case "news_sources":
            let sources = news?.sources ?? []
            if sources.isEmpty { return "No hay ningún periódico en Prensa." }
            let groups = news?.groups ?? []
            let head = groups.isEmpty ? "Todavía no hay grupos (se crean con press_group).\n" : "Grupos: " + groups.joined(separator: ", ") + "\n"
            return head + sources.map { "- \($0.name) [" + ($0.group ?? "sin grupo") + "] — " + ($0.feed.count > 80 ? String($0.feed.prefix(80)) + "…" : $0.feed) }.joined(separator: "\n")

        case "news_group":
            // Mete uno o varios periódicos en un grupo (el grupo se crea solo); sin grupo, los saca del suyo.
            guard let news else { throw StoreError("Prensa no está disponible.") }
            let names = (a["names"] as? [String]) ?? str("name").map { [$0] } ?? []
            guard !names.isEmpty else { throw StoreError("Falta «names»: los nombres de los periódicos (ver press_sources).") }
            let group = (str("group") ?? "").trimmingCharacters(in: .whitespaces)
            func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
            var done: [String] = [], missing: [String] = []
            for name in names {
                let q = fold(name)
                if let found = news.sources.first(where: { fold($0.name) == q }) ?? news.sources.first(where: { fold($0.name).contains(q) }) {
                    news.setGroup(found.id, group.isEmpty ? nil : group)
                    done.append(found.name)
                } else {
                    missing.append(name)
                }
            }
            var out = done.isEmpty ? "No se ha cambiado ninguno." : (group.isEmpty ? "Sin grupo ahora: " : "En el grupo «\(group)»: ") + done.joined(separator: ", ") + "."
            if !missing.isEmpty { out += " No hay ningún periódico llamado: " + missing.joined(separator: ", ") + ". Los que hay: " + news.sources.map(\.name).joined(separator: ", ") + "." }
            return out

        case "news_remove":
            guard let news, let name = str("name") else { throw StoreError("Falta el parámetro «name».") }
            let q = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
            guard let found = news.sources.first(where: { fold($0.name) == q }) ?? news.sources.first(where: { fold($0.name).contains(q) }) else {
                throw StoreError("No hay ningún periódico llamado «\(name)». Los que hay: " + news.sources.map(\.name).joined(separator: ", "))
            }
            news.remove(found.id)
            return "Quitado de Prensa: \(found.name)."

        case "news":
            guard let news else { return "No hay noticias." }
            var items = news.items
            if let name = str("source") {
                let q = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                items = items.filter { $0.source.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).contains(q) }
            }
            if items.isEmpty { return "No hay noticias" + (str("source").map { " de «\($0)»" } ?? "") + " ahora mismo." }
            let limit = max(1, min(60, (a["limit"] as? NSNumber)?.intValue ?? 15))
            let relative = RelativeDateTimeFormatter()
            relative.locale = Locale(identifier: "es_ES")
            relative.unitsStyle = .short
            return items.prefix(limit).map { item in
                var line = "- [\(item.source)] \(item.title)"
                if item.dated, item.date != .distantPast { line += " · " + relative.localizedString(for: item.date, relativeTo: Date()) }
                return line + " · " + item.id
            }.joined(separator: "\n")

        case "attach":
            guard let raw = str("path") else { throw StoreError("Falta el parámetro «path».") }
            let path = (raw as NSString).expandingTildeInPath
            guard let data = FileManager.default.contents(atPath: path) else {
                throw StoreError("No se puede leer «\(path)». Tiene que ser la ruta completa de una imagen en este Mac (o una dirección https).")
            }
            return try saveAttachment(data, name: (path as NSString).lastPathComponent)

        case "link_remove":
            guard let links, let raw = str("url") else { throw StoreError("Falta el parámetro «url».") }
            let q = raw.lowercased()
            guard let found = links.links.first(where: { $0.url.lowercased() == q || $0.path.lowercased() == q })
                    ?? links.links.first(where: { $0.title.lowercased() == q })
                    ?? links.links.first(where: { $0.url.lowercased().contains(q) }) else {
                throw StoreError("No hay ningún enlace que coincida con «\(raw)». Usa `links_list` para verlos.")
            }
            links.delete(found.id)
            return "Enlace quitado: \(found.title)."

        case "links":
            guard let links else { return "No hay enlaces." }
            let kind = str("kind")?.lowercased()
            var out: [String] = []
            if kind != "local", !links.web.isEmpty { out.append("Enlaces web:\n" + links.web.map { "- \($0.title)" + ($0.group.map { " [\($0)]" } ?? "") + " — " + ($0.url.count > 80 ? String($0.url.prefix(80)) + "…" : $0.url) }.joined(separator: "\n")) }
            if kind != "web", !links.local.isEmpty { out.append("Enlaces locales (carpetas del Mac):\n" + links.local.map { "- \($0.title) — \($0.path)" }.joined(separator: "\n")) }
            return out.isEmpty ? "No hay enlaces." : out.joined(separator: "\n\n")

        case "link_add":
            guard let links, let raw = str("url") else { throw StoreError("Falta el parámetro «url».") }
            if raw.hasPrefix("/") || raw.hasPrefix("~") {
                let path = (raw as NSString).expandingTildeInPath
                guard FileManager.default.fileExists(atPath: path) else { throw StoreError("No existe «\(path)» en este Mac.") }
                links.addLocal(URL(fileURLWithPath: path))
                return "Enlace local guardado: \(path)"
            }
            guard let url = LinkStore.normalized(raw) else { throw StoreError("«\(raw)» no parece una dirección web. Ejemplo: gmail.com") }
            // «group» puede venir vacío a propósito (quitar del grupo), así que no vale el lector que descarta los vacíos.
            let group = (a["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let old = links.web.first(where: { $0.url == url.absoluteString }) {
                guard let group else { return "Ese enlace ya estaba guardado." }
                links.setGroup(old.id, group)
                return group.isEmpty ? "Ese enlace ya estaba: ahora está sin grupo." : "Ese enlace ya estaba: ahora está en el grupo «\(group)»."
            }
            let named = (group ?? "").isEmpty ? nil : group
            links.save(LinkItem(title: str("title") ?? "", url: url.absoluteString, group: named))
            return "Enlace web guardado: \(url.absoluteString)" + (named.map { " (grupo «\($0)»)" } ?? "")

        default:
            throw StoreError("La app no sabe hacer «\(op)». Puede que haya que actualizar AlvidiNote.")
        }
    }
}
