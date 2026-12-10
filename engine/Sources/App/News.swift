import SwiftUI
import AppKit
import ImageIO

// MARK: - Prensa: las últimas noticias de los periódicos que elijas

/// Un periódico (o cualquier web con noticias) y la dirección de su canal de titulares.
struct NewsSource: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    /// La dirección de la que se leen las noticias: un canal de titulares o, si la web no tiene, su portada.
    var feed: String
    /// «pagina» cuando la web no publica un canal y los titulares se sacan de su portada.
    var mode: String?
    /// El grupo en el que lo has metido («Videojuegos», «Deporte»…), para leer solo los de un tema.
    var group: String?
}

struct NewsItem: Identifiable, Equatable {
    /// La dirección de la noticia: sirve para no repetirla.
    let id: String
    let title: String
    let summary: String
    let source: String
    var date: Date
    let image: URL?
    /// Falso cuando la web no dice cuándo salió la noticia (titulares sacados de la portada).
    var dated = true
    var link: URL? { URL(string: id) }
}

@MainActor
final class NewsStore: ObservableObject {
    @Published private(set) var sources: [NewsSource] = []
    /// Todas las noticias, de la más reciente a la más antigua.
    @Published private(set) var items: [NewsItem] = []
    @Published private(set) var loading = false
    @Published private(set) var lastUpdate: Date?
    /// Periódicos que no se han podido leer en la última actualización.
    @Published private(set) var failed: [String] = []
    /// La noticia que se está leyendo en el panel lateral (nil: panel cerrado).
    @Published var reading: NewsItem?
    private var root: URL?
    private var bySource: [String: [NewsItem]] = [:]

    private var file: URL? { root?.appendingPathComponent("prensa.json") }

    func load(root: URL?) {
        self.root = root
        bySource = [:]
        items = []
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([NewsSource].self, from: data) else { sources = []; return }
        sources = saved
    }

    /// Los periódicos y grupos pueden haberse cambiado desde el otro programa (AlvidiNote o el de Prensa aparte):
    /// al volver a este, se recogen del disco.
    func syncFromDisk() {
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([NewsSource].self, from: data), saved != sources else { return }
        let known = Set(sources.map(\.id))
        sources = saved
        rebuild()
        if saved.contains(where: { !known.contains($0.id) }) { Task { await refresh() } }
    }

    private func persist() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(sources).write(to: file, options: .atomic)
    }

    /// Los grupos que hay, en el orden en que aparecen.
    var groups: [String] {
        var out: [String] = []
        for source in sources { if let g = source.group, !g.isEmpty, !out.contains(g) { out.append(g) } }
        return out
    }

    /// Mete un periódico en un grupo (nil o vacío: lo saca). Un grupo existe mientras tenga algún periódico.
    func setGroup(_ id: String, _ group: String?) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        let name = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        sources[i].group = name.isEmpty ? nil : name
        persist()
        Journal.log("Prensa: " + (name.isEmpty ? "saca un periódico de su grupo" : "mete un periódico en un grupo"))
    }

    /// Cambia el nombre de un grupo (o, con un nombre vacío, lo deshace: sus periódicos quedan sin grupo).
    func renameGroup(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard old != name else { return }
        for i in sources.indices where sources[i].group == old { sources[i].group = name.isEmpty ? nil : name }
        persist()
        Journal.log("Prensa: " + (name.isEmpty ? "deshace un grupo" : "cambia el nombre de un grupo"))
    }

    /// Periódicos de los que no ha llegado ninguna noticia ni hoy ni ayer, aunque se han podido leer. Puede ser
    /// que publiquen poco, o que la dirección esté mal puesta: se avisa para que el usuario lo revise.
    var quiet: Set<String> {
        guard lastUpdate != nil, !loading else { return [] }
        let alive = Set(items.map(\.source))
        return Set(sources.map(\.name)).subtracting(alive).subtracting(failed)
    }

    /// Los nombres de los periódicos de ese grupo (vacío: todos).
    func names(inGroup group: String) -> Set<String> {
        Set((group.isEmpty ? sources : sources.filter { $0.group == group }).map(\.name))
    }

    func remove(_ id: String) {
        sources.removeAll { $0.id == id }
        bySource[id] = nil
        persist()
        rebuild()
    }

    /// Añade una web cualquiera: busca dónde publica sus titulares. Devuelve un aviso si no lo encuentra.
    func add(address raw: String) async -> String? {
        NewsFeed.refused = nil
        guard let found = await NewsFeed.discover(raw) else {
            // El detalle técnico de lo que contestó la web va al diario, no a la cara del usuario.
            Journal.log("Prensa: no se han podido leer los titulares de una web (\(NewsFeed.firstTrace.components(separatedBy: ", empieza").first ?? ""))")
            if let code = NewsFeed.refused {
                return "Esa web no deja entrar a AlvidiNote ahora mismo (ha respondido con un \(code)). Suele ser un bloqueo temporal o por exceso de peticiones; prueba más tarde."
            }
            return "No encuentro los titulares de esa web: no todas los publican de forma que se puedan leer desde fuera. Si en la web hay un enlace «RSS», pega ese."
        }
        guard !sources.contains(where: { $0.feed == found.feed }) else { return "Ese periódico ya lo tienes." }
        sources.append(found)
        persist()
        await refresh()
        return nil
    }

    /// Si hace más de un cuarto de hora de la última vez (o nunca se ha hecho), vuelve a mirar.
    func refreshIfStale() {
        if let lastUpdate, Date().timeIntervalSince(lastUpdate) < 15 * 60, !items.isEmpty { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !loading, !sources.isEmpty else { return }
        loading = true
        var missed: [String] = []
        // Todos los periódicos a la vez, fuera del hilo principal: la pantalla no espera a ninguno.
        let results = await withTaskGroup(of: (NewsSource, [NewsItem]?).self) { group -> [(NewsSource, [NewsItem]?)] in
            for source in sources { group.addTask { (source, await NewsFeed.load(source)) } }
            var all: [(NewsSource, [NewsItem]?)] = []
            for await result in group { all.append(result) }
            return all
        }
        for (source, found) in results {
            if let found { bySource[source.id] = stamped(found) } else { missed.append(source.name) }
        }
        failed = missed.sorted()
        lastUpdate = Date()
        loading = false
        rebuild()
    }

    /// Las noticias sacadas de una portada no traen fecha: se les pone la del momento en que se vieron por
    /// primera vez (y se recuerda), para que las nuevas vayan saliendo arriba como las demás.
    private func stamped(_ found: [NewsItem]) -> [NewsItem] {
        guard found.contains(where: { !$0.dated }) else { return found }
        var seen = (UserDefaults.standard.dictionary(forKey: "prensaVistas") as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        let firstTime = !found.contains { seen[$0.id] != nil }
        var out = found
        for (index, item) in found.enumerated() where !item.dated {
            if let known = seen[item.id] {
                out[index].date = Date(timeIntervalSince1970: known)
            } else {
                // La primera vez se reparten hacia atrás en el orden de la portada, para no tapar todo lo demás.
                let when = firstTime ? now - Double(index + 1) * 20 * 60 : now - Double(index)
                seen[item.id] = when
                out[index].date = Date(timeIntervalSince1970: when)
            }
        }
        if seen.count > 1500 {
            let keep = seen.sorted { $0.value > $1.value }.prefix(1000)
            seen = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(seen, forKey: "prensaVistas")
        return out
    }

    private func rebuild() {
        var seen = Set<String>()
        let known = Set(sources.map(\.id))
        // Solo lo de hoy y lo de ayer: lo anterior ya no es noticia y no se enseña, aunque la web lo siga listando.
        // Un sitio que publica poco puede quedarse unos días sin nada, y es lo esperado.
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date())) ?? Date.distantPast
        let merged = bySource.filter { known.contains($0.key) }.values.flatMap { $0 }
            .filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }
            .filter { seen.insert($0.id).inserted }
        items = Array(merged.prefix(4000))
    }
}

/// Descarga y lectura de un canal de titulares (RSS o Atom). Todo ocurre fuera del hilo principal.
enum NewsFeed {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"]
        return URLSession(configuration: config)
    }()

    /// Cómo se presenta AlvidiNote cuando una web rechaza a quien dice ser un navegador (Reddit, por ejemplo,
    /// corta a los que se hacen pasar por Safari y deja pasar a los programas que dicen quiénes son).
    /// El último «no» de una web (403, 429…), para poder decir por qué no se han podido leer sus titulares.
    static var refused: Int?
    /// Qué pasó con la primera dirección que se pidió, para poder explicar un fallo.
    static var trace = ""
    static var firstTrace = ""

    private static let ownAgent = "macos:com.alvidinote.app:1.0 (lector personal de titulares)"

    /// Descarga una dirección. Devuelve también dónde ha acabado, por si la web redirige a otro sitio.
    private static func fetchFollowing(_ url: URL) async -> (data: Data, final: URL)? {
        func attempt(_ agent: String?) async -> (data: Data, final: URL, status: Int)? {
            var request = URLRequest(url: url)
            if let agent { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                trace = "respuesta \(status), \(data.count) bytes, empieza por «\(String(decoding: data.prefix(70), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))»"
                return (data, response.url ?? url, status)
            } catch {
                trace = "sin respuesta: \(error.localizedDescription)"
                return nil
            }
        }
        // Reddit va directo con el nombre propio; a los demás solo si rechazan el primer intento.
        let reddit = (url.host ?? "").hasSuffix("reddit.com")
        guard var got = await attempt(reddit ? ownAgent : nil) else { return nil }
        if [401, 403, 429].contains(got.status), let again = await attempt(reddit ? nil : ownAgent) { got = again }
        guard (200..<300).contains(got.status) else { if [401, 403, 429].contains(got.status) { refused = got.status }; return nil }
        return (got.data, got.final)
    }

    private static func fetch(_ url: URL) async -> Data? { await fetchFollowing(url)?.data }

    static func load(_ source: NewsSource) async -> [NewsItem]? {
        guard let url = URL(string: source.feed), let got = await fetchFollowing(url) else { return nil }
        if source.mode == "pagina" {
            let found = headlines(in: got.data, page: got.final, source: source.name)
            return found.isEmpty ? nil : found
        }
        let parsed = FeedParser(source: source.name).parse(got.data)
        return parsed.items.isEmpty ? nil : parsed.items
    }

    private static func text(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Plan B para webs sin canal de titulares: los titulares de su portada (los enlaces que van dentro de
    /// un título). No traen fecha ni foto; la foto se busca luego en la propia noticia.
    static func headlines(in data: Data, page: URL, source: String) -> [NewsItem] {
        guard let html = text(data) else { return [] }
        let ns = html as NSString
        let patterns = [
            #"<h[1-4]\b[^>]*>(?:\s|<(?!a\b)[^>]*>)*<a\b[^>]*?href=["']([^"'#]+)["'][^>]*>(.*?)</a>"#,
            #"<a\b[^>]*?href=["']([^"'#]+)["'][^>]*>(?:\s|<(?!h[1-4]\b)[^>]*>)*<h[1-4]\b[^>]*>(.*?)</h[1-4]>"#,
        ]
        var found: [(Int, NewsItem)] = []
        var seen = Set<String>()
        let host = (page.host ?? "").replacingOccurrences(of: "www.", with: "")
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { continue }
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges == 3 {
                let href = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
                let title = NewsText.plain(ns.substring(with: match.range(at: 2)))
                guard title.count >= 25, title.count <= 220,
                      let link = URL(string: href, relativeTo: page)?.absoluteURL, let linkHost = link.host,
                      linkHost.hasSuffix(host), link.path.count > 1, seen.insert(link.absoluteString).inserted else { continue }
                found.append((match.range.location, NewsItem(id: link.absoluteString, title: title, summary: "", source: source,
                                                              date: Date(), image: nil, dated: false)))
            }
        }
        // En el orden en que salen en la portada: lo de arriba suele ser lo último.
        return found.sorted { $0.0 < $1.0 }.prefix(30).map(\.1)
    }

    /// A partir de lo que escriba el usuario (la dirección principal de la web, un enlace cualquiera de ella,
    /// o solo su nombre), encuentra dónde publica sus titulares.
    static func discover(_ raw: String) async -> NewsSource? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var starts: [String] = []
        if text.contains("://") {
            starts = [text]
        } else if text.contains(".") {
            starts = ["https://" + text]
        } else {
            // Solo un nombre («marca»): se prueba con las terminaciones habituales.
            let name = text.lowercased().replacingOccurrences(of: " ", with: "")
            starts = ["https://www.\(name).com", "https://www.\(name).es"]
        }
        for start in starts {
            guard let url = URL(string: start), url.host != nil else { continue }
            if let found = await discover(from: url) { return found }
        }
        return nil
    }

    /// «Xataka - Tecnología y gadgets» → «Xataka». Si no queda nada útil, el nombre de la web.
    private static func cleanName(_ title: String, page: URL) -> String {
        let fallback = (page.host ?? "").replacingOccurrences(of: "www.", with: "")
        var name = NewsText.plain(title)
        for separator in [" | ", " - ", " – ", " — ", ": ", " · ", " // "] {
            if let cut = name.range(of: separator) { name = String(name[..<cut.lowerBound]) }
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let dull = ["portada", "rss", "home", "inicio", "noticias", "últimas noticias", "ultimas noticias"]
        return name.isEmpty || name.count > 30 || dull.contains(name.lowercased()) ? fallback : name
    }

    private static func discover(from url: URL) async -> NewsSource? {
        func asSource(_ feedURL: URL, page: URL) async -> NewsSource? {
            guard let data = await fetch(feedURL) else { return nil }
            let parsed = FeedParser(source: "").parse(data)
            guard !parsed.items.isEmpty else { return nil }
            return NewsSource(name: cleanName(parsed.title, page: page), feed: feedURL.absoluteString)
        }

        // 1. Se descarga lo que ha puesto. Puede ser ya el canal, o la portada de la web.
        let got = await fetchFollowing(url)
        firstTrace = trace
        guard let first = got else { return nil }
        let page = first.final
        let parsed = FeedParser(source: "").parse(first.data)
        if !parsed.items.isEmpty {
            return NewsSource(name: cleanName(parsed.title, page: page), feed: url.absoluteString)
        }

        // 2. La portada suele decir dónde está su canal; si no, cualquier enlace que huela a canal.
        if let html = String(data: first.data, encoding: .utf8) ?? String(data: first.data, encoding: .isoLatin1) {
            var candidates: [String] = []
            let ns = html as NSString
            func collect(_ pattern: String) {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
                for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(6) {
                    let tag = ns.substring(with: match.range)
                    if let href = tag.range(of: #"href=["']([^"']+)["']"#, options: .regularExpression) {
                        candidates.append(String(String(tag[href]).dropFirst(6).dropLast(1)).replacingOccurrences(of: "&amp;", with: "&"))
                    }
                }
            }
            collect(#"<link[^>]+application/(?:rss|atom)\+xml[^>]*>"#)
            collect(#"<a[^>]+href=["'][^"']*(?:rss|feed|atom)[^"']*["'][^>]*>"#)
            for candidate in candidates.prefix(8) {
                if let feedURL = URL(string: candidate, relativeTo: page)?.absoluteURL, let found = await asSource(feedURL, page: page) { return found }
            }
        }

        // 3. Los sitios habituales: colgando de la dirección que ha puesto y de la raíz de la web.
        var bases: [URL] = [page.absoluteString.hasSuffix("/") ? page : page.appendingPathComponent("")]
        if let root = URL(string: "\(page.scheme ?? "https")://\(page.host ?? "")/"), root != bases[0] { bases.append(root) }
        for base in bases {
            for path in ["rss", "feed", "rss.xml", "feed.xml", "atom.xml", "index.xml", "rss/", "feed/"] {
                if let feedURL = URL(string: path, relativeTo: base)?.absoluteURL, let found = await asSource(feedURL, page: page) { return found }
            }
        }

        // 4. Sin canal: si la portada tiene titulares reconocibles, se leen de ahí.
        if headlines(in: first.data, page: page, source: "").count >= 5 {
            var name = (page.host ?? "").replacingOccurrences(of: "www.", with: "")
            if let html = text(first.data), let range = html.range(of: #"<title[^>]*>(.*?)</title>"#, options: [.regularExpression, .caseInsensitive]) {
                name = cleanName(String(html[range]), page: page)
            }
            return NewsSource(name: name, feed: page.absoluteString, mode: "pagina")
        }
        return nil
    }

    /// Lo que se saca de la página de una noticia que viene de una portada: su foto y cuándo se publicó.
    static func pageInfo(of article: URL) async -> (image: URL?, published: Date?, lead: String) {
        guard let data = await fetch(article), let html = text(data.prefix(300_000)) else { return (nil, nil, "") }
        return (await mainImage(in: html, of: article), published(in: html), lead(in: html))
    }

    private static let leadPatterns = [
        #"<meta[^>]+property=["']og:description["'][^>]+content="([^"]+)""#,
        #"<meta[^>]+content="([^"]+)"[^>]+property=["']og:description["']"#,
        #"<meta[^>]+name=["']description["'][^>]+content="([^"]+)""#,
        #"<meta[^>]+content="([^"]+)"[^>]+name=["']description["']"#,
        #"<h2[^>]*>(.*?)</h2>"#,
    ]

    /// La entradilla de una noticia: lo que su página pone bajo el titular (descripción o primer subtítulo).
    static func lead(in html: String) -> String {
        let ns = html as NSString
        for pattern in leadPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { continue }
            let found = NewsText.clean(NewsText.plain(ns.substring(with: m.range(at: 1))))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if found.count >= 30 { return found }
        }
        return ""
    }

    private static let publishedPatterns = [
        #"<meta[^>]+property=["']article:published_time["'][^>]+content=["']([^"']+)["']"#,
        #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']article:published_time["']"#,
        #""datePublished"\s*:\s*"([^"]+)""#,
        #"itemprop=["']datePublished["'][^>]+(?:content|datetime)=["']([^"']+)["']"#,
        #"<time[^>]+datetime=["']([^"']+)["']"#,
    ]

    /// Cuándo se publicó, según lo que la propia página declara para los buscadores.
    static func published(in html: String) -> Date? {
        let ns = html as NSString
        for pattern in publishedPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { continue }
            let raw = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let iso = ISO8601DateFormatter()
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
                iso.formatOptions = options
                if let date = iso.date(from: raw) { return date > Date().addingTimeInterval(3600) ? nil : date }
            }
            // Sin zona horaria («2026-12-06T10:30:00»): se toma como hora local.
            let plain = DateFormatter()
            plain.locale = Locale(identifier: "en_US_POSIX")
            for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
                plain.dateFormat = format
                if let date = plain.date(from: String(raw.prefix(format.count - (format.contains("'T'") ? 2 : 0)))) { return date }
            }
        }
        return nil
    }

    /// La foto principal de una noticia, leída de su propia página (para las que no la traen).
    static func mainImage(of article: URL) async -> URL? {
        guard let data = await fetch(article), let html = text(data.prefix(300_000)) else { return nil }
        return await mainImage(in: html, of: article)
    }

    static func mainImage(in page: String, of article: URL) async -> URL? {
        let html = String(page.prefix(300_000))
        for pattern in [#"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#,
                        #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']"#,
                        #"<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = html as NSString
            if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges == 2 {
                let value = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
                if let url = URL(string: value, relativeTo: article)?.absoluteURL { return url }
            }
        }
        return nil
    }
}

enum NewsText {
    static func plain(_ html: String) -> String { FeedParser.plain(html) }

    private static let named: [String: String] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ", "laquo": "«", "raquo": "»", "hellip": "…",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "mdash": "—", "ndash": "–", "euro": "€", "iquest": "¿", "iexcl": "¡",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ", "uuml": "ü", "ccedil": "ç",
        "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú", "Ntilde": "Ñ", "Uuml": "Ü", "ordm": "º", "ordf": "ª", "deg": "°",
    ]
    private static let entity = try! NSRegularExpression(pattern: "&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z]{2,8});")
    private static let tag = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let lineBreak = try! NSRegularExpression(pattern: "<br\\s*/?>|</(p|div|li)>", options: [.caseInsensitive])
    private static let spaces = try! NSRegularExpression(pattern: "\\s+")

    /// Un trozo de HTML como texto limpio: sin etiquetas y con todos los caracteres especiales resueltos.
    static func clean(_ html: String) -> String {
        // Los saltos de línea pasan a ser espacios; el resto de etiquetas (enlaces, negritas) se quitan sin dejar hueco,
        // para que no quede un espacio delante de las comas.
        var s = lineBreak.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: " ")
        s = tag.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        let ns = s as NSString
        let found = entity.matches(in: s, range: NSRange(location: 0, length: ns.length))
        if !found.isEmpty {
            let out = NSMutableString(string: s)
            for match in found.reversed() {
                let code = ns.substring(with: match.range(at: 1))
                var value: String?
                if code.hasPrefix("#x") { value = UInt32(code.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) } }
                else if code.hasPrefix("#") { value = UInt32(code.dropFirst(), radix: 10).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) } }
                else { value = named[code] }
                if let value { out.replaceCharacters(in: match.range, with: value) }
            }
            s = out as String
        }
        s = spaces.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " ")
        return s.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: Leer una noticia dentro de la app

/// El texto de una noticia, ya limpio: párrafos y algún título intermedio.
struct NewsArticle: Equatable {
    struct Block: Identifiable, Equatable {
        let id: Int
        let heading: Bool
        let text: String
    }
    var blocks: [Block]
    var image: URL?
}

extension NewsFeed {
    private static let junk = try! NSRegularExpression(
        pattern: "<(script|style|noscript|figure|aside|nav|footer|form|svg|button|select|iframe|template)\\b.*?</\\1>",
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let piece = try! NSRegularExpression(
        pattern: "<(p|h2|h3)\\b[^>]*>(.*?)</\\1>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    /// Frases que delatan un párrafo que no es de la noticia (avisos, suscripciones, pies de página).
    private static let noise = ["cookies", "suscríbete", "suscribete", "newsletter", "todos los derechos", "iniciar sesión", "inicia sesión",
                                "regístrate", "política de privacidad", "aviso legal", "síguenos en", "siguenos en", "whatsapp", "javascript"]

    /// Descarga una noticia y saca solo lo que se lee: sin menús, anuncios ni avisos.
    static func article(_ url: URL) async -> NewsArticle? {
        guard let data = await fetch(url), let html = text(data.prefix(3_000_000)) else { return nil }
        var blocks = paragraphs(in: html)
        if blocks.reduce(0, { $0 + $1.count }) < 400, let body = articleBody(in: html), body.reduce(0, { $0 + $1.count }) > blocks.reduce(0, { $0 + $1.count }) {
            blocks = body
        }
        var out: [NewsArticle.Block] = []
        for (index, text) in blocks.prefix(120).enumerated() {
            let heading = text.hasPrefix("\u{1}")
            out.append(.init(id: index, heading: heading, text: heading ? String(text.dropFirst()) : text))
        }
        while out.last?.heading == true { out.removeLast() }
        return NewsArticle(blocks: out, image: await mainImage(in: html, of: url))
    }

    /// Los párrafos de la noticia. Los títulos intermedios van marcados con un carácter inicial.
    private static func paragraphs(in page: String) -> [String] {
        var html = junk.stringByReplacingMatches(in: page, range: NSRange(location: 0, length: (page as NSString).length), withTemplate: " ")
        // Si la web marca dónde está el artículo, solo se mira ahí.
        if let from = html.range(of: "<article", options: .caseInsensitive),
           let to = html.range(of: "</article>", options: [.caseInsensitive, .backwards]), from.lowerBound < to.lowerBound {
            html = String(html[from.lowerBound..<to.upperBound])
        }
        let ns = html as NSString
        var out: [String] = []
        var seen = Set<String>()
        for match in piece.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            let inner = ns.substring(with: match.range(at: 2))
            let text = NewsText.clean(inner)
            if kind == "p" {
                guard text.count >= 50 else { continue }
                let low = text.lowercased()
                guard !noise.contains(where: { low.contains($0) }), seen.insert(text).inserted else { continue }
                out.append(text)
            } else {
                // Un título con enlace es de otra noticia, no un apartado de esta.
                guard !out.isEmpty, text.count >= 4, text.count <= 140, !inner.lowercased().contains("<a "), seen.insert(text).inserted else { continue }
                if out.last?.hasPrefix("\u{1}") == true { out.removeLast() }
                out.append("\u{1}" + text)
            }
        }
        return out
    }

    /// Plan B: el texto que muchos periódicos dejan escrito para los buscadores («articleBody»).
    private static func articleBody(in html: String) -> [String]? {
        guard let key = html.range(of: "\"articleBody\"") else { return nil }
        var rest = html[key.upperBound...].unicodeScalars.makeIterator()
        var started = false, escaped = false
        var length = 0
        var raw = String.UnicodeScalarView()
        while let c = rest.next() {
            if !started {
                if c == "\"" { started = true } else if c != ":" && !CharacterSet.whitespacesAndNewlines.contains(c) { return nil }
                continue
            }
            if escaped { raw.append(c); escaped = false; continue }
            if c == "\\" { raw.append(c); escaped = true; continue }
            if c == "\"" { break }
            raw.append(c)
            length += 1
            if length > 200_000 { return nil }
        }
        guard let data = ("\"" + String(raw) + "\"").data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String else { return nil }
        var out: [String] = []
        for line in body.components(separatedBy: .newlines) {
            let text = NewsText.clean(line)
            guard text.count >= 30 else { continue }
            // Si viene todo en un bloque, se parte cada pocas frases para que se pueda leer.
            if text.count > 900 {
                var current = ""
                var sentences = 0
                for part in text.components(separatedBy: ". ") {
                    current += (current.isEmpty ? "" : ". ") + part
                    sentences += 1
                    if sentences >= 4 && current.count > 350 { out.append(current + "."); current = ""; sentences = 0 }
                }
                if !current.isEmpty { out.append(current) }
            } else {
                out.append(text)
            }
        }
        return out.isEmpty ? nil : out
    }
}

/// Lector de RSS y Atom.
private final class FeedParser: NSObject, XMLParserDelegate {
    private let source: String
    private(set) var items: [NewsItem] = []
    private(set) var title = ""
    private var inItem = false
    private var text = ""
    private var fields: [String: String] = [:]
    private var image: String?

    init(source: String) { self.source = source }

    func parse(_ data: Data) -> FeedParser {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return self
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item", "entry":
            inItem = true
            fields = [:]
            image = nil
        case "link" where inItem:
            // Atom: la dirección va en un atributo.
            if let href = attributes["href"], (attributes["rel"] ?? "alternate") == "alternate", fields["link"] == nil { fields["link"] = href }
        case "media:content", "media:thumbnail", "enclosure":
            guard inItem, image == nil, let url = attributes["url"] else { return }
            let type = attributes["type"] ?? attributes["medium"] ?? ""
            if name == "media:thumbnail" || type.isEmpty || type.contains("image") { image = url }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(data: block, encoding: .utf8) ?? "" }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inItem {
            if name == "title", title.isEmpty { title = value }
            return
        }
        switch name {
        case "title", "pubDate", "published", "updated", "dc:date", "description", "summary", "content:encoded", "content", "guid", "id":
            if fields[name] == nil, !value.isEmpty { fields[name] = value }
        case "link":
            if fields["link"] == nil, !value.isEmpty { fields["link"] = value }
        case "item", "entry":
            inItem = false
            finish()
        default: break
        }
    }

    private func finish() {
        let link = fields["link"] ?? fields["guid"] ?? fields["id"] ?? ""
        guard link.hasPrefix("http"), let rawTitle = fields["title"] else { return }
        let body = fields["description"] ?? fields["summary"] ?? fields["content:encoded"] ?? fields["content"] ?? ""
        var picture = image
        // Sin imagen declarada, vale la primera que venga dentro del texto.
        if picture == nil {
            let html = (fields["content:encoded"] ?? "") + body
            if let found = html.range(of: #"<img[^>]+src=["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]),
               let src = html[found].range(of: #"src=["']([^"']+)["']"#, options: .regularExpression) {
                picture = String(html[found][src].dropFirst(5).dropLast(1))
            }
        }
        let stamp = fields["pubDate"] ?? fields["published"] ?? fields["updated"] ?? fields["dc:date"] ?? ""
        items.append(NewsItem(id: link, title: Self.plain(rawTitle), summary: String(Self.plain(body).prefix(220)), source: source,
                              date: Self.date(stamp) ?? Date.distantPast,
                              image: picture.flatMap { URL(string: $0.replacingOccurrences(of: "&amp;", with: "&")) },
                              dated: Self.date(stamp) != nil))
    }

    static func plain(_ html: String) -> String { NewsText.clean(html) }

    private static let rfc822: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z"].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private static func date(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        if let iso = parseISO(text) { return iso }
        for formatter in rfc822 { if let d = formatter.date(from: text) { return d } }
        return nil
    }
}

// MARK: Imágenes

/// Las fotos de las noticias: se bajan fuera del hilo principal, se reducen al tamaño al que se ven
/// y se guardan en memoria. Pintar fotos enormes a tamaño pequeño es de lo que más frena al deslizar.
final class NewsImages {
    static let shared = NewsImages()
    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 80 << 20)
        return URLSession(configuration: config)
    }()

    init() { cache.countLimit = 160 }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    private var pageInfo: [URL: (image: URL?, published: Date?, lead: String)] = [:]
    private let lock = NSLock()

    /// La página de una noticia se lee una sola vez y de ahí salen la foto y la hora de publicación.
    private func info(ofArticle article: URL) async -> (image: URL?, published: Date?, lead: String) {
        lock.lock()
        if let known = pageInfo[article] { lock.unlock(); return known }
        lock.unlock()
        let found = await NewsFeed.pageInfo(of: article)
        lock.lock()
        pageInfo[article] = found
        lock.unlock()
        return found
    }

    /// La foto de una noticia que no la trae: se busca en su página.
    func photo(ofArticle article: URL) async -> URL? { await info(ofArticle: article).image }

    /// Cuándo se publicó una noticia que viene de una portada (que no da la hora).
    func published(ofArticle article: URL) async -> Date? { await info(ofArticle: article).published }

    /// La entradilla de una noticia que llega sin resumen.
    func lead(ofArticle article: URL) async -> String { await info(ofArticle: article).lead }

    func load(_ url: URL, maxPixels: Int) async -> NSImage? {
        if let hit = cached(url) { return hit }
        guard let (data, _) = try? await session.data(from: url) else { return nil }
        let image: NSImage? = await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

struct NewsPhoto: View {
    let url: URL?
    /// La página de la noticia, por si no trae foto y hay que buscarla allí.
    var article: URL? = nil
    let maxPixels: Int
    @State private var image: NSImage?

    var body: some View {
        // La foto va encima de un fondo que es el que ocupa sitio: así una foto muy apaisada rellena su hueco
        // recortada, en vez de ensanchar la tarjeta y montarla sobre la de al lado.
        Color.primary.opacity(0.06)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "newspaper").font(.title2).foregroundStyle(.tertiary)
                }
            }
            .clipped()
        .task(id: url ?? article) {
            var source = url
            if source == nil, let article { source = await NewsImages.shared.photo(ofArticle: article) }
            guard let source else { image = nil; return }
            if let hit = NewsImages.shared.cached(source) { image = hit; return }
            image = await NewsImages.shared.load(source, maxPixels: maxPixels)
        }
    }
}
