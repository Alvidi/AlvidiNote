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
        guard let file, let raw = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(InvestData.self, from: raw) else { data = InvestData(); return }
        data = saved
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

// MARK: - Gráfica

/// La línea de una gráfica, como forma: recibe su hueco directamente, sin medirlo aparte.
/// (Medirlo con un lector de geometría obligaba a rehacer la gráfica en cada fotograma al deslizar.)
private struct SparkShape: Shape {
    let points: [Double]
    /// Cerrada por abajo, para rellenarla.
    var closed = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !points.isEmpty else { return path }
        let lo = points.min() ?? 0
        let span = max((points.max() ?? 1) - lo, 0.0000001)
        let step = rect.width / CGFloat(max(points.count - 1, 1))
        for (i, value) in points.enumerated() {
            let point = CGPoint(x: rect.minX + CGFloat(i) * step, y: rect.minY + rect.height * (1 - CGFloat((value - lo) / span)))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

struct Sparkline: View {
    let points: [Double]
    var filled = false

    var body: some View {
        let _ = Perf.hit("Grafica")
        let up = (points.last ?? 0) >= (points.first ?? 0)
        let color = up ? Theme.green : Theme.red
        ZStack {
            if filled, points.count > 1 {
                SparkShape(points: points, closed: true)
                    .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            }
            SparkShape(points: points)
                .stroke(color, style: StrokeStyle(lineWidth: filled ? 2 : 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Precio y subida de un producto, con sus estados de «cargando» y «sin datos».
private struct PriceLabel: View {
    let symbol: String
    var big = false
    @EnvironmentObject var market: MarketStore

    var body: some View {
        if let quote = market.quote(symbol) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(Money.price(quote.price, quote.currency))
                    .font(big ? .title2.weight(.semibold) : .callout.weight(.medium)).monospacedDigit()
                ChangePill(symbol: symbol)
            }
        } else if market.hasFailed(symbol) {
            Text("Sin datos").font(.caption).foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

/// La subida o bajada del periodo, en una pastilla de color.
private struct ChangePill: View {
    let symbol: String
    @EnvironmentObject var market: MarketStore

    var body: some View {
        if let change = market.quote(symbol)?.change {
            let color = change >= 0 ? Theme.green : Theme.red
            HStack(spacing: 3) {
                Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right").font(.system(size: 8, weight: .bold))
                Text(Money.percent(change).dropFirst()).font(.caption.weight(.medium)).monospacedDigit()
            }
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
        }
    }
}

// MARK: - Pantalla

enum AddTarget: Identifiable {
    case watch
    case portfolio(String)
    var id: String {
        switch self {
        case .watch: return "seguimiento"
        case .portfolio(let id): return id
        }
    }
}

struct InvestScreen: View {
    @EnvironmentObject var market: MarketStore
    @State private var adding: AddTarget?
    @State private var detail: Holding?
    @State private var naming = false
    @State private var newName = ""
    @State private var namingSimple = false
    @State private var noting: SimpleInvestment?

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                summary
                watchSection
                simpleSection
                // Las carteras por productos solo salen si ya hay alguna creada: lo normal es usar «Mis inversiones».
                if !market.data.portfolios.isEmpty { portfolioSection }
                Text("Los precios salen de Yahoo Finance, sin cuenta y sin conexión con tu banco. Las acciones llevan unos minutos de retraso y los fondos publican un valor al día. Lo que apuntas aquí se guarda solo en tu carpeta de datos.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 36).padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .pullToRefresh("inversiones") { market.refresh() }
        .navigationTitle("Inversiones")
        .onAppear { market.ensureAll() }
        // Mientras la pantalla está abierta, los precios se refrescan solos cada cinco minutos.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                market.refresh()
            }
        }
        .sheet(item: $adding) { target in AddSheet(target: target) }
        .sheet(item: $detail) { item in DetailSheet(item: item) }
        .alert("Nueva cartera", isPresented: $naming) {
            TextField("Nombre", text: $newName)
            Button("Crear") { market.addPortfolio(named: newName) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Por ejemplo «Fondos» o «Acciones».")
        }
        .alert("Añadir inversión", isPresented: $namingSimple) {
            TextField("Nombre", text: $newName)
            Button("Añadir") { market.addSimple(named: newName) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Por ejemplo «Cartera del banco». Luego apuntas el dinero que metes y lo que vale.")
        }
        .sheet(item: $noting) { item in MoneySheet(investment: item) }
    }

    /// La versión sencilla: sin productos. Apuntas el dinero que metes y lo que vale, y ves cómo va.
    private var simpleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Mis inversiones").font(.title3.weight(.semibold))
                Spacer()
                Button { newName = ""; namingSimple = true } label: { Label("Añadir inversión", systemImage: "plus") }
            }
            if market.simple.isEmpty {
                EmptyNote(symbol: "banknote", text: "Añades una inversión, apuntas el dinero que vas metiendo y, cuando quieras, lo que vale según tu banco. Aquí ves cuánto has ganado o perdido. No hace falta saber qué productos tiene dentro.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(market.simple) { item in
                        SimpleCard(item: item, onNote: { noting = item })
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Inversiones").font(.system(size: 30, weight: .bold))
                HStack(spacing: 6) {
                    Text(market.updatedText).font(.caption).foregroundStyle(.secondary)
                    Button { market.refresh() } label: { Image(systemName: "arrow.clockwise").font(.caption) }
                        .buttonStyle(.borderless).help("Actualizar los precios ahora")
                }
            }
            Spacer()
            Picker("", selection: $market.range) {
                ForEach(MarketRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 230)
        }
        .padding(.top, 30)
    }

    /// Lo que suman todas las carteras, cuando hay algo apuntado.
    @ViewBuilder
    private var summary: some View {
        let totals = market.data.portfolios.map { market.total(of: $0) }
        let value = totals.reduce(0) { $0 + $1.value } + market.simple.reduce(0) { $0 + $1.value }
        let invested = totals.reduce(0) { $0 + $1.invested } + market.simple.reduce(0) { $0 + $1.contributed }
        if value > 0 {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Todo lo que tienes apuntado").font(.caption).foregroundStyle(.secondary)
                    Text(Money.euros(value)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                }
                if invested > 0 {
                    let gain = value - invested
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ganancia sobre lo pagado").font(.caption).foregroundStyle(.secondary)
                        Text("\(gain >= 0 ? "+" : "−")\(Money.euros(abs(gain)))   \(Money.percent(gain / invested))")
                            .font(.title3.weight(.medium)).monospacedDigit()
                            .foregroundStyle(gain >= 0 ? Theme.green : Theme.red)
                    }
                }
                Spacer()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.green.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.green.opacity(0.22)))
        }
    }

    private var watchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Seguimiento").font(.title3.weight(.semibold))
                Spacer()
                Button { adding = .watch } label: { Label("Añadir", systemImage: "plus") }
            }
            if market.data.watch.isEmpty {
                EmptyNote(symbol: "eye", text: "Añade lo que quieras tener a la vista: Bitcoin, una acción, un fondo… Se busca por nombre, por símbolo o por ISIN.")
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(market.data.watch) { item in
                        WatchCard(item: item, onOpen: { detail = item }, onRemove: { market.removeWatch(item.id) })
                    }
                }
            }
        }
    }

    private var portfolioSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Carteras").font(.title3.weight(.semibold))
                Spacer()
                Button { newName = ""; naming = true } label: { Label("Nueva cartera", systemImage: "plus") }
            }
            if market.data.portfolios.isEmpty {
                EmptyNote(symbol: "briefcase", text: "Crea una cartera para agrupar lo que tienes invertido: apuntas cada producto, cuánto tienes y cuánto pagaste, y aquí ves lo que vale hoy.")
            } else {
                ForEach(market.data.portfolios) { portfolio in
                    PortfolioBlock(portfolio: portfolio, onAdd: { adding = .portfolio(portfolio.id) }, onOpen: { detail = $0 })
                }
            }
        }
    }
}

// MARK: - Inversión sencilla

enum MoneyInput {
    /// Entiende «1.234,56», «1234,56», «1234.56» y «-500».
    static func parse(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "€", with: "").replacingOccurrences(of: " ", with: "")
        guard !text.isEmpty else { return nil }
        if text.contains(",") { text = text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(text)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let prettyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }

    /// «2026-12-04» → «4 dic 2026».
    static func pretty(_ day: String) -> String {
        guard let date = dayFormatter.date(from: day) else { return day }
        return prettyFormatter.string(from: date)
    }
}

private struct SimpleCard: View {
    let item: SimpleInvestment
    let onNote: () -> Void
    @EnvironmentObject var market: MarketStore
    @State private var showHistory = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.name).font(.headline)
                Spacer()
                Menu {
                    Button(showHistory ? "Ocultar los apuntes" : "Ver los apuntes") { showHistory.toggle() }
                    Divider()
                    Button("Eliminar…", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if item.entries.isEmpty {
                Text("Todavía no has apuntado nada.").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Money.euros(item.value)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                        if item.contributed > 0 {
                            Text("\(item.gain >= 0 ? "+" : "−")\(Money.euros(abs(item.gain)))   \(Money.percent(item.gain / item.contributed))")
                                .font(.callout.weight(.medium)).monospacedDigit()
                                .foregroundStyle(item.gain >= 0 ? Theme.green : Theme.red)
                        }
                        Text("Has metido \(Money.euros(item.contributed))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if item.history.count > 1 {
                        Sparkline(points: item.history, filled: true).frame(width: 130, height: 54)
                    }
                }
                Text(item.lastValued.map { "Valor apuntado el \(MoneyInput.pretty($0))" } ?? "Aún no has apuntado cuánto vale: de momento cuenta lo que has metido.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            Button(action: onNote) { Label("Apuntar", systemImage: "plus") }
                .buttonStyle(.borderedProminent).tint(Theme.green).controlSize(.small)
            if showHistory, !item.entries.isEmpty {
                Divider()
                ForEach(item.entries.sorted { $0.date > $1.date }) { entry in
                    HStack(spacing: 10) {
                        Text(MoneyInput.pretty(entry.date)).font(.caption).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
                        if let added = entry.added {
                            Text(added >= 0 ? "Metes \(Money.euros(added))" : "Sacas \(Money.euros(-added))").font(.caption)
                        }
                        if let value = entry.value { Text("Vale \(Money.euros(value))").font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                        Button { market.removeEntry(entry.id, from: item.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.borderless).help("Quitar este apunte")
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1)))
        .confirmationDialog("¿Eliminar «\(item.name)» y todos sus apuntes?", isPresented: $confirmDelete) {
            Button("Eliminar", role: .destructive) { market.removeSimple(item.id) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Un apunte nuevo: dinero que metes, lo que vale hoy, o las dos cosas.
private struct MoneySheet: View {
    let investment: SimpleInvestment
    @EnvironmentObject var market: MarketStore
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var added = ""
    @State private var value = ""
    @State private var withdrawing = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Apuntar en «\(investment.name)»").font(.title2.weight(.semibold))
            Form {
                DatePicker("Día", selection: $date, displayedComponents: .date)
                Picker("Movimiento", selection: $withdrawing) {
                    Text("Meto dinero").tag(false)
                    Text("Saco dinero").tag(true)
                }
                .pickerStyle(.segmented)
                TextField(withdrawing ? "Dinero que saco (€)" : "Dinero que meto (€)", text: $added, prompt: Text("Déjalo vacío si no mueves dinero"))
                TextField("Lo que vale todo hoy (€)", text: $value, prompt: Text("Lo que te dice tu banco; vacío si no lo sabes"))
            }
            Text("Puedes rellenar una cosa, la otra o las dos. Si apuntas el valor, es el total después del movimiento.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.green)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func save() {
        let hasAdded = !added.trimmingCharacters(in: .whitespaces).isEmpty
        let hasValue = !value.trimmingCharacters(in: .whitespaces).isEmpty
        guard hasAdded || hasValue else { message = "Escribe al menos una de las dos cantidades."; return }
        var amount: Double?
        var worth: Double?
        if hasAdded {
            guard let n = MoneyInput.parse(added), n > 0 else { message = "No entiendo la cantidad del movimiento. Prueba con algo como 500 o 1.250,50."; return }
            amount = withdrawing ? -n : n
        }
        if hasValue {
            guard let n = MoneyInput.parse(value), n >= 0 else { message = "No entiendo el valor. Prueba con algo como 10.480,30."; return }
            worth = n
        }
        market.addEntry(MoneyEntry(date: MoneyInput.day(date), added: amount, value: worth), to: investment.id)
        dismiss()
    }
}

private struct EmptyNote: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 28)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

/// Tarjeta de un producto en seguimiento. Al pasar el ratón sale el botón para quitarlo.
private struct WatchCard: View {
    let item: Holding
    var onOpen: () -> Void = {}
    var onRemove: (() -> Void)? = nil
    @EnvironmentObject var market: MarketStore
    @State private var hover = false

    var body: some View {
        let _ = Perf.hit("TarjetaInv")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(item.symbol).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let onRemove {
                    Button { onRemove() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .opacity(hover ? 1 : 0)
                    .help("Quitar del seguimiento")
                }
            }
            Group {
                if let quote = market.quote(item.symbol), quote.points.count > 1 {
                    Sparkline(points: quote.points, filled: true)
                } else if market.hasFailed(item.symbol) {
                    Text("Sin datos para este periodo").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            }
            .frame(height: 56)
            HStack(alignment: .center) {
                if let quote = market.quote(item.symbol) {
                    Text(Money.price(quote.price, quote.currency)).font(.title3.weight(.semibold)).monospacedDigit()
                } else if !market.hasFailed(item.symbol) {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                ChangePill(symbol: item.symbol)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hover ? 0.075 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.09)))
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .onHover { hover = $0 }
        .contextMenu {
            Button { onOpen() } label: { Label("Ver gráfica", systemImage: "chart.xyaxis.line") }
            if let onRemove {
                Button(role: .destructive) { onRemove() } label: { Label("Quitar del seguimiento", systemImage: "trash") }
            }
        }
        .onAppear { market.ensure(item.symbol) }
    }
}

private struct PortfolioBlock: View {
    let portfolio: Portfolio
    let onAdd: () -> Void
    let onOpen: (Holding) -> Void
    @EnvironmentObject var market: MarketStore
    @State private var confirmDelete = false
    @State private var renaming = false
    @State private var name = ""

    /// Un color por producto, para la barra de reparto y el punto de cada fila.
    static let palette: [Color] = [Theme.green, .blue, .orange, .purple, .pink, Theme.yellow, .teal, Theme.red, .indigo, .brown, .mint, .cyan]
    static func color(_ index: Int) -> Color { palette[index % palette.count] }

    var body: some View {
        let total = market.total(of: portfolio)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "briefcase.fill").foregroundStyle(Theme.green)
                Text(portfolio.name).font(.title3.weight(.semibold))
                Text("\(portfolio.holdings.count) \(portfolio.holdings.count == 1 ? "producto" : "productos")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if total.value > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text((total.complete ? "" : "≈ ") + Money.euros(total.value)).font(.title3.weight(.semibold)).monospacedDigit()
                        if total.invested > 0 {
                            let gain = total.value - total.invested
                            Text("\(gain >= 0 ? "+" : "−")\(Money.euros(abs(gain)))  ·  \(Money.percent(gain / total.invested))")
                                .font(.caption).monospacedDigit().foregroundStyle(gain >= 0 ? Theme.green : Theme.red)
                        }
                    }
                }
                Menu {
                    Button { onAdd() } label: { Label("Añadir producto", systemImage: "plus") }
                    Button { name = portfolio.name; renaming = true } label: { Label("Cambiar nombre", systemImage: "pencil") }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Eliminar cartera", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if total.value > 0 { allocation(total.value) }
            if portfolio.holdings.isEmpty {
                Text("Todavía no hay nada en esta cartera.").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Text("Producto").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16)
                    Text("Precio").frame(width: 190, alignment: .trailing)
                    Text("Tengo").frame(width: 90, alignment: .trailing)
                    Text("Pagué (€)").frame(width: 90, alignment: .trailing)
                    Text("Vale hoy").frame(width: 130, alignment: .trailing)
                    Color.clear.frame(width: 18, height: 1)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(Array(portfolio.holdings.enumerated()), id: \.element.id) { index, holding in
                    Divider()
                    HoldingRow(holding: holding, portfolioId: portfolio.id, color: Self.color(index), onOpen: onOpen)
                }
            }
            Button { onAdd() } label: { Label("Añadir producto", systemImage: "plus") }
                .buttonStyle(.borderless).padding(.top, 2)
        }
        .homeBlock()
        .confirmationDialog("¿Eliminar la cartera «\(portfolio.name)»?", isPresented: $confirmDelete) {
            Button("Eliminar cartera", role: .destructive) { market.removePortfolio(portfolio.id) }
        } message: {
            Text("Solo se borra lo que apuntaste aquí. No afecta a tus inversiones de verdad.")
        }
        .alert("Nombre de la cartera", isPresented: $renaming) {
            TextField("Nombre", text: $name)
            Button("Guardar") { market.renamePortfolio(portfolio.id, to: name) }
            Button("Cancelar", role: .cancel) {}
        }
    }

    /// Barra con el peso de cada producto en la cartera.
    private func allocation(_ total: Double) -> some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(portfolio.holdings.enumerated()), id: \.element.id) { index, holding in
                    if let value = market.value(of: holding), value > 0 {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Self.color(index))
                            .frame(width: max(2, (geo.size.width - CGFloat(portfolio.holdings.count) * 2) * CGFloat(value / total)))
                            .help("\(holding.name): \(Money.percent(value / total).dropFirst())")
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 7)
    }
}

private struct HoldingRow: View {
    let holding: Holding
    let portfolioId: String
    let color: Color
    let onOpen: (Holding) -> Void
    @EnvironmentObject var market: MarketStore
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Button { onOpen(holding) } label: {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(holding.name).font(.callout.weight(.medium)).lineLimit(1)
                        Text(holding.symbol).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 8) {
                if let quote = market.quote(holding.symbol), quote.points.count > 1 {
                    Sparkline(points: quote.points).frame(width: 70, height: 26)
                }
                PriceLabel(symbol: holding.symbol)
            }
            .frame(width: 190, alignment: .trailing)
            TextField("—", value: Binding(get: { holding.units }, set: { var h = holding; h.units = $0; market.update(h, in: portfolioId) }), format: .number)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                .help("Cuántas acciones o participaciones tienes")
            TextField("—", value: Binding(get: { holding.invested }, set: { var h = holding; h.invested = $0; market.update(h, in: portfolioId) }), format: .number)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                .help("Cuánto pagaste en total, en euros")
            VStack(alignment: .trailing, spacing: 1) {
                if let value = market.value(of: holding) {
                    Text(Money.euros(value)).font(.callout.weight(.medium)).monospacedDigit()
                    if let paid = holding.invested, paid > 0 {
                        Text(Money.percent((value - paid) / paid)).font(.caption).monospacedDigit()
                            .foregroundStyle(value >= paid ? Theme.green : Theme.red)
                    }
                } else {
                    Text("—").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 130, alignment: .trailing)
            Button { market.removeHolding(holding.id, from: portfolioId) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 18)
            .opacity(hover ? 1 : 0)
            .help("Quitar de la cartera")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button { onOpen(holding) } label: { Label("Ver gráfica", systemImage: "chart.xyaxis.line") }
            Button(role: .destructive) { market.removeHolding(holding.id, from: portfolioId) } label: { Label("Quitar de la cartera", systemImage: "trash") }
        }
        .onAppear { market.ensure(holding.symbol) }
    }
}

// MARK: - Añadir

private struct AddSheet: View {
    let target: AddTarget
    @EnvironmentObject var market: MarketStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var searched = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Añadir").font(.title3.weight(.semibold))
            HStack {
                TextField("Bitcoin, Nvidia, Inditex… o el ISIN de un fondo", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { run() }
                Button("Buscar") { run() }.disabled(text.trimmingCharacters(in: .whitespaces).count < 2)
            }
            if searching {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Buscando…").foregroundStyle(.secondary) }
            } else if searched && hits.isEmpty {
                Text("No he encontrado nada con eso. Si es un fondo, prueba con su ISIN exacto.").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(hits) { hit in
                        Button {
                            switch target {
                            case .watch: market.addWatch(hit)
                            case .portfolio(let id): market.addHolding(hit, to: id)
                            }
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(hit.name).lineLimit(1)
                                    Text("\(hit.symbol)  ·  \(hit.kind)  ·  \(hit.exchange)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "plus.circle").foregroundStyle(Theme.green)
                            }
                            .padding(.vertical, 7).padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 430)
        .onAppear { focused = true }
    }

    private func run() {
        let query = text
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
        searching = true
        Task {
            let found = await MarketAPI.search(query)
            hits = found
            searching = false
            searched = true
        }
    }
}

// MARK: - Detalle con la gráfica grande

private struct DetailSheet: View {
    let item: Holding
    @EnvironmentObject var market: MarketStore
    @Environment(\.dismiss) private var dismiss

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.title2.weight(.semibold)).lineLimit(2)
                    Text(item.symbol).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                PriceLabel(symbol: item.symbol, big: true)
            }
            Picker("", selection: $market.range) {
                ForEach(MarketRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            if let quote = market.quote(item.symbol), quote.points.count > 1 {
                Sparkline(points: quote.points, filled: true).frame(height: 240)
                HStack {
                    if let first = quote.first { Text(Self.day.string(from: first)) }
                    Spacer()
                    Text("Mín. \(Money.price(quote.points.min() ?? 0, quote.currency))   Máx. \(Money.price(quote.points.max() ?? 0, quote.currency))")
                    Spacer()
                    if let last = quote.last { Text(Self.day.string(from: last)) }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if market.hasFailed(item.symbol) {
                Text("No hay datos de este producto para ese periodo.").foregroundStyle(.secondary).frame(height: 240)
            } else {
                ProgressView().frame(maxWidth: .infinity).frame(height: 240)
            }
            HStack {
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear { market.ensure(item.symbol) }
        .onChange(of: market.range) { market.ensure(item.symbol) }
    }
}

// MARK: - Bloque de Inicio

struct HomeMarkets: View {
    @EnvironmentObject var market: MarketStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        let _ = Perf.hit("InvInicio")
        if !market.data.watch.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Inversiones").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ver todo") { model.route = .invest }.buttonStyle(.borderless)
                }
                AdaptiveGrid(minimum: 190, maximum: 260, spacing: 12) {
                    ForEach(market.data.watch.prefix(6)) { item in
                        WatchCard(item: item, onOpen: { model.route = .invest })
                    }
                }
            }
            .homeBlock()
        }
    }
}
