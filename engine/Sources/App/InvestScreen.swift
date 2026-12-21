import SwiftUI
import AppKit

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
            SoloButton(kind: .invest)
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
                    .environment(\.locale, Locale.padded)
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
    /// Cuántas tarjetas caben en una fila con el ancho de ahora.
    @State private var slots = 6

    var body: some View {
        if !market.data.watch.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Inversiones").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ver todo") { model.route = .invest }.buttonStyle(.borderless)
                }
                // Una sola fila, como Noticias: cuanto más ancha la ventana, más tarjetas entran; el resto, en «Ver todo».
                AdaptiveGrid(minimum: Self.card, maximum: 260, spacing: Self.gap) {
                    ForEach(market.data.watch.prefix(slots)) { item in
                        WatchCard(item: item, onOpen: { model.route = .invest })
                    }
                }
                .background(GeometryReader { geo in
                    Color.clear.onChange(of: geo.size.width, initial: true) { _, width in
                        let fit = Self.fit(in: width)
                        if fit != slots { slots = fit }
                    }
                })
            }
            .homeBlock()
        }
    }

    /// Ancho mínimo de una tarjeta y separación entre tarjetas.
    static let card: CGFloat = 190
    static let gap: CGFloat = 12

    /// Cuántas tarjetas caben en una fila de este ancho (al menos una).
    static func fit(in width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        return max(1, Int((width + gap) / (card + gap)))
    }
}
