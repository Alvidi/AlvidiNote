import SwiftUI
import AppKit

// MARK: - Inversiones: seguimiento de precios y carteras propias
//
// No se conecta con ningún banco ni cuenta: solo consulta precios públicos (Yahoo Finance)
// de lo que el usuario apunta a mano. Lo apuntado se guarda en inversiones.json, en su carpeta de datos.

struct Holding: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    /// Código con el que se pide el precio (NVDA, SAN.MC, BTC-EUR, 0P0001B99V.F…).
    var symbol: String
    var name: String
    /// Acciones o participaciones que se tienen. Vacío: solo se sigue el precio.
    var units: Double?
    /// Lo que se pagó en total, en euros.
    var invested: Double?
}

struct Portfolio: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var holdings: [Holding] = []
}

/// Un apunte de una inversión sencilla: dinero que se mete (o se saca, en negativo) y/o lo que vale todo ese día.
struct MoneyEntry: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    /// Día del apunte, como «2026-12-04».
    var date: String
    var added: Double?
    var value: Double?
}

/// Inversión sencilla: sin productos ni precios. Solo cuánto has metido y cuánto vale, apuntado a mano.
struct SimpleInvestment: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var entries: [MoneyEntry] = []

    private var ordered: [MoneyEntry] { entries.sorted { $0.date < $1.date } }
    /// Todo lo que se ha metido, menos lo retirado.
    var contributed: Double { entries.reduce(0) { $0 + ($1.added ?? 0) } }
    /// Lo que vale después de cada apunte: manda el último valor apuntado; el dinero añadido después se le suma.
    var history: [Double] {
        var current = 0.0
        return ordered.map { entry in
            if let value = entry.value { current = value } else { current += entry.added ?? 0 }
            return current
        }
    }
    var value: Double { history.last ?? 0 }
    var gain: Double { value - contributed }
    /// El día del último valor apuntado a mano.
    var lastValued: String? { ordered.last { $0.value != nil }?.date }
}

struct InvestData: Codable, Equatable {
    var watch: [Holding] = []
    var portfolios: [Portfolio] = []
    var simple: [SimpleInvestment]?
}

struct Quote: Equatable, Sendable {
    var price: Double
    var currency: String
    var points: [Double]
    var first: Date?
    var last: Date?

    /// Subida o bajada en el periodo que se está viendo, en tanto por uno.
    var change: Double? {
        guard let start = points.first, start != 0 else { return nil }
        return (price - start) / start
    }
}

struct SearchHit: Identifiable, Sendable {
    let symbol: String
    let name: String
    let kind: String
    let exchange: String
    var id: String { symbol }
}

enum MarketRange: String, CaseIterable, Identifiable {
    case week = "1S", month = "1M", half = "6M", year = "1A", five = "5A"
    var id: String { rawValue }
    var query: (range: String, interval: String) {
        switch self {
        case .week: return ("5d", "1d")
        case .month: return ("1mo", "1d")
        case .half: return ("6mo", "1d")
        case .year: return ("1y", "1d")
        case .five: return ("5y", "1wk")
        }
    }
}

@MainActor
final class MarketStore: ObservableObject {
    @Published private(set) var data = InvestData()
    @Published private(set) var quotes: [String: Quote] = [:]
    @Published private(set) var failed: Set<String> = []
    @Published var range: MarketRange = .month { didSet { if range != oldValue { ensureAll() } } }

    private var root: URL?
    private var loading: Set<String> = []
    private var fetched: [String: Date] = [:]
    /// Cuántos euros vale una unidad de cada moneda.
    @Published private(set) var rates: [String: Double] = ["EUR": 1]

    private var file: URL? { root?.appendingPathComponent("inversiones.json") }

    func load(root: URL?) {
        self.root = root
        // Si el archivo está pero no se entiende, se aparta una copia antes de empezar de cero: nada se pisa.
        guard let file, let saved = Unreadable.load(InvestData.self, from: file, what: "Inversiones") else { data = InvestData(); return }
        data = saved
    }

    /// Lo apuntado puede haberse cambiado desde el otro programa (AlvidiNote o el de Inversiones aparte):
    /// al volver a este, se recoge del disco.
    func syncFromDisk() {
        guard let file, let raw = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(InvestData.self, from: raw), saved != data else { return }
        data = saved
        ensureAll()
    }

    private func persist() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(data).write(to: file, options: .atomic)
    }

    // MARK: Lo que apunta el usuario

    func addWatch(_ hit: SearchHit) {
        guard !data.watch.contains(where: { $0.symbol == hit.symbol }) else { return }
        data.watch.append(Holding(symbol: hit.symbol, name: hit.name))
        persist()
        ensure(hit.symbol)
    }

    func removeWatch(_ id: String) {
        data.watch.removeAll { $0.id == id }
        persist()
    }

    func addPortfolio(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        data.portfolios.append(Portfolio(name: clean.isEmpty ? "Cartera" : clean))
        persist()
    }

    func renamePortfolio(_ id: String, to name: String) {
        guard let i = data.portfolios.firstIndex(where: { $0.id == id }) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        data.portfolios[i].name = clean
        persist()
    }

    func removePortfolio(_ id: String) {
        data.portfolios.removeAll { $0.id == id }
        persist()
    }

    func addHolding(_ hit: SearchHit, to portfolio: String) {
        guard let i = data.portfolios.firstIndex(where: { $0.id == portfolio }) else { return }
        data.portfolios[i].holdings.append(Holding(symbol: hit.symbol, name: hit.name))
        persist()
        ensure(hit.symbol)
    }

    func update(_ holding: Holding, in portfolio: String) {
        guard let i = data.portfolios.firstIndex(where: { $0.id == portfolio }),
              let j = data.portfolios[i].holdings.firstIndex(where: { $0.id == holding.id }),
              data.portfolios[i].holdings[j] != holding else { return }
        data.portfolios[i].holdings[j] = holding
        persist()
    }

    func removeHolding(_ id: String, from portfolio: String) {
        guard let i = data.portfolios.firstIndex(where: { $0.id == portfolio }) else { return }
        data.portfolios[i].holdings.removeAll { $0.id == id }
        persist()
    }

    // MARK: Inversiones sencillas (dinero metido y valor, a mano)

    var simple: [SimpleInvestment] { data.simple ?? [] }

    func addSimple(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        data.simple = simple + [SimpleInvestment(name: clean)]
        persist()
    }

    func removeSimple(_ id: String) {
        data.simple = simple.filter { $0.id != id }
        persist()
    }

    func addEntry(_ entry: MoneyEntry, to id: String) {
        var all = simple
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].entries.append(entry)
        data.simple = all
        persist()
    }

    func removeEntry(_ entryId: String, from id: String) {
        var all = simple
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].entries.removeAll { $0.id == entryId }
        data.simple = all
        persist()
    }

    // MARK: Precios

    private func key(_ symbol: String) -> String { symbol + "|" + range.rawValue }

    func quote(_ symbol: String) -> Quote? { quotes[key(symbol)] }
    func hasFailed(_ symbol: String) -> Bool { failed.contains(key(symbol)) }

    /// Pide el precio y la gráfica de un símbolo si no se tienen o ya tienen más de diez minutos.
    func ensure(_ symbol: String) {
        let k = key(symbol)
        if let when = fetched[k], Date().timeIntervalSince(when) < 600, quotes[k] != nil { return }
        guard !loading.contains(k) else { return }
        loading.insert(k)
        let query = range.query
        Task {
            let result = await MarketAPI.loadQuote(symbol, range: query.range, interval: query.interval)
            loading.remove(k)
            fetched[k] = Date()
            if let quote = result {
                quotes[k] = quote
                failed.remove(k)
                lastUpdate = Date()
                ensureRate(quote.currency)
            } else {
                failed.insert(k)
            }
        }
    }

    @Published private(set) var lastUpdate: Date?

    /// Vuelve a pedir todos los precios, aunque sean recientes.
    func refresh() {
        fetched.removeAll()
        ensureAll()
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "HH:mm"
        return f
    }()

    var updatedText: String {
        guard let lastUpdate else { return "Precios sin cargar todavía" }
        return "Precios actualizados a las " + Self.clock.string(from: lastUpdate)
    }

    func ensureAll() {
        for h in data.watch { ensure(h.symbol) }
        for p in data.portfolios { for h in p.holdings { ensure(h.symbol) } }
    }

    private func ensureRate(_ currency: String) {
        guard rates[currency] == nil, !loading.contains("fx" + currency) else { return }
        loading.insert("fx" + currency)
        Task {
            let quote = await MarketAPI.loadQuote(currency + "EUR=X", range: "5d", interval: "1d")
            loading.remove("fx" + currency)
            if let quote { rates[currency] = quote.price }
        }
    }

    /// Lo que vale hoy, en euros, lo que se tiene de un producto.
    func value(of holding: Holding) -> Double? {
        guard let units = holding.units, let quote = quote(holding.symbol), let rate = rates[quote.currency] else { return nil }
        return units * quote.price * rate
    }

    func total(of portfolio: Portfolio) -> (value: Double, invested: Double, complete: Bool) {
        var value = 0.0, invested = 0.0, complete = true
        for h in portfolio.holdings where h.units != nil {
            if let v = self.value(of: h) { value += v } else { complete = false }
            invested += h.invested ?? 0
        }
        return (value, invested, complete)
    }
}

// MARK: - Red (precios públicos de Yahoo Finance)

enum MarketAPI {

    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                FileHandle.standardError.write(Data("Mercados: \(url.host ?? "") respondió \(status) a \(url.path)\n".utf8))
                return nil
            }
            return data
        } catch {
            FileHandle.standardError.write(Data("Mercados: sin respuesta de \(url.host ?? "") (\(error.localizedDescription))\n".utf8))
            return nil
        }
    }

    static func loadQuote(_ symbol: String, range: String, interval: String) async -> Quote? {
        let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
        guard let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(escaped)?range=\(range)&interval=\(interval)"),
              let data = await get(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chart = json["chart"] as? [String: Any],
              let result = (chart["result"] as? [[String: Any]])?.first,
              let meta = result["meta"] as? [String: Any] else { return nil }
        let stamps = (result["timestamp"] as? [NSNumber]) ?? []
        let closes = (((result["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any]) ?? []
        var points: [Double] = []
        var first: Date?, last: Date?
        for (i, raw) in closes.enumerated() {
            // Hay días sin dato (festivos, fondos que publican tarde): se saltan.
            guard let value = (raw as? NSNumber)?.doubleValue, value.isFinite, value > 0 else { continue }
            points.append(value)
            if i < stamps.count {
                let date = Date(timeIntervalSince1970: stamps[i].doubleValue)
                if first == nil { first = date }
                last = date
            }
        }
        let price = (meta["regularMarketPrice"] as? NSNumber)?.doubleValue ?? points.last
        guard let price, price > 0 else { return nil }
        if points.isEmpty { points = [price] }
        let currency = ((meta["currency"] as? String) ?? "EUR").uppercased()
        FileHandle.standardError.write(Data("Mercados: \(symbol) \(price) \(currency), \(points.count) puntos\n".utf8))
        return Quote(price: price, currency: currency, points: points, first: first, last: last)
    }

    /// Busca por nombre, símbolo o ISIN.
    static func search(_ text: String) async -> [SearchHit] {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return [] }
        var parts = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: clean), URLQueryItem(name: "quotesCount", value: "10"),
                             URLQueryItem(name: "newsCount", value: "0"), URLQueryItem(name: "lang", value: "es-ES"),
                             URLQueryItem(name: "region", value: "ES")]
        guard let url = parts?.url, let data = await get(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let quotes = json["quotes"] as? [[String: Any]] else { return [] }
        return quotes.compactMap { q in
            guard let symbol = q["symbol"] as? String else { return nil }
            let name = (q["longname"] as? String) ?? (q["shortname"] as? String) ?? symbol
            return SearchHit(symbol: symbol, name: name, kind: kindName((q["quoteType"] as? String) ?? ""),
                             exchange: (q["exchDisp"] as? String) ?? (q["exchange"] as? String) ?? "")
        }
    }

    static func kindName(_ raw: String) -> String {
        switch raw.uppercased() {
        case "EQUITY": return "Acción"
        case "MUTUALFUND": return "Fondo"
        case "ETF": return "ETF"
        case "CRYPTOCURRENCY": return "Cripto"
        case "INDEX": return "Índice"
        case "CURRENCY": return "Divisa"
        case "FUTURE": return "Futuro"
        default: return raw.capitalized
        }
    }
}

// MARK: - Formato de números

enum Money {
    /// Un formateador por moneda y precisión, hecho una vez: se pintan decenas de precios cada vez.
    private static var formatters: [String: NumberFormatter] = [:]

    static func price(_ value: Double, _ currency: String) -> String {
        let digits = value < 10 ? 4 : 2
        let key = "\(currency)|\(digits)"
        let f: NumberFormatter
        if let cached = formatters[key] {
            f = cached
        } else {
            f = NumberFormatter()
            f.locale = Locale(identifier: "es_ES")
            f.numberStyle = .currency
            f.currencyCode = currency
            f.maximumFractionDigits = digits
            f.minimumFractionDigits = 2
            formatters[key] = f
        }
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.2f %@", value, currency)
    }

    static func euros(_ value: Double) -> String { price(value, "EUR") }

    static func percent(_ fraction: Double) -> String {
        String(format: "%@%.2f %%", fraction >= 0 ? "+" : "−", abs(fraction) * 100).replacingOccurrences(of: ".", with: ",")
    }
}
