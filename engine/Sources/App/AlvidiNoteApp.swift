import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var quitSignal: DispatchSourceSignal?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // «Instalar lo probado» cierra la app con una señal: se trata igual que ⌘Q, para que lo pendiente se guarde.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        quitSignal = source
        // Si mientras está abierta instalan una versión nueva, sale la franja amarilla para reiniciar.
        AppUpdate.shared.start()
    }

    /// Al cerrar: lo que se estaba escribiendo (en el texto, en una celda, en una nota rápida) se guarda ya,
    /// sin esperar al medio segundo de siempre.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            // Una celda o un campo a medio escribir se da por terminado: así se guarda lo escrito.
            for window in NSApp.windows { _ = window.makeFirstResponder(nil) }
            PageDoc.flushAll()
            StickyStore.current?.flushPending()
            TypingTiming.flush()
        }
        PrefsMirror.flushPending()
    }
}

struct AlvidiNoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @StateObject private var calendar = CalendarStore()
    @StateObject private var links = LinkStore()
    @StateObject private var markets = MarketStore()
    @StateObject private var stickies = StickyStore()
    @StateObject private var news = NewsStore()

    /// Las secciones fijas, en el orden de la barra lateral: ⌃⌘1, ⌃⌘2…
    private static let sections: [(title: String, route: Route)] = [
        ("Inicio", .home), ("Calendario", .calendar), ("Enlaces web", .links), ("Enlaces locales", .localLinks),
        ("Inversiones", .invest), ("Notas rápidas", .notes), ("Prensa", .news),
    ]

    /// Pasa al calendario las filas con fecha de las bases de datos conectadas.
    private func linkCalendar() {
        calendar.openPage = { [weak model] id in
            // Desde el programa aparte no hay páginas que enseñar: se trae AlvidiNote al frente.
            if Solo.current != nil { SoloApps.openMain() } else { model?.route = .page(id) }
        }
        let linked = model.linkedEvents()
        calendar.setLinked(linked.events, tags: linked.tags)
    }

    var body: some Scene {
        Window(Solo.current?.title ?? (TestMode.on ? "AlvidiNote · PRUEBAS" : "AlvidiNote"), id: Solo.current.map { "solo-" + $0.rawValue } ?? "main") {
            Group {
                // Los programas aparte de Calendario y Prensa son este mismo programa enseñando solo esa parte.
                if let solo = Solo.current { SoloRoot(kind: solo) } else { RootView() }
            }
                .environmentObject(model)
                .environmentObject(calendar)
                .environmentObject(links)
                .environmentObject(markets)
                .environmentObject(stickies)
                .environmentObject(news)
                .tint(Theme.green)
                .frame(minWidth: Solo.current == nil ? 860 : 620, minHeight: 540)
                // Versión nueva instalada con la app abierta: franja amarilla con «Reiniciar».
                .modifier(UpdateBanner())
                // La copia de pruebas se distingue de un vistazo: una franja naranja abajo del todo.
                .modifier(TestBanner())
                .onReceive(model.diskChanged) { linkCalendar() }
                // Al volver a este programa: lo que se haya cambiado en Prensa desde el otro, se recoge.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in news.syncFromDisk(); markets.syncFromDisk() }
                // Un archivo de datos que no se ha podido leer: se avisa (su copia ya está apartada).
                .onReceive(NotificationCenter.default.publisher(for: Unreadable.notice)) { note in
                    // Si salen dos avisos a la vez (por ejemplo, dos archivos ilegibles), se enseñan juntos.
                    if let text = note.object as? String {
                        if let shown = model.errorMessage, !shown.contains(text) { model.errorMessage = shown + "\n\n" + text }
                        else { model.errorMessage = text }
                    }
                }
                .onChange(of: model.store?.root, initial: true) { _, root in
                    calendar.load(root: root); links.load(root: root); markets.load(root: root); stickies.load(root: root); news.load(root: root)
                    linkCalendar()
                    // Las copias de seguridad, los asistentes y el mantenimiento de los programas aparte los lleva solo el principal.
                    // La copia de pruebas tampoco: ni copias a iCloud, ni asistentes, ni programas aparte.
                    guard Solo.current == nil, !TestMode.on else { return }
                    BackupCenter.shared.start(root: root)
                    AgentDesk.shared.start(root: root, calendar: calendar, stickies: stickies, links: links, news: news, markets: markets, model: model)
                    SoloApps.shared.refreshIfStale()
                }
        }
        .defaultSize(width: 1180, height: 760)
        // Sin título en la barra de la ventana, dicho a SwiftUI y no solo a la ventana: si no, SwiftUI lo vuelve a
        // enseñar en cada cambio de pantalla, WindowChrome lo oculta otra vez y la barra entera se recoloca dos
        // veces. Eran unas décimas de segundo perdidas al abrir cada página.
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            UndoCommands()
            CommandGroup(replacing: .newItem) {
                Button("Nueva página") { model.createPage() }
                    .keyboardShortcut("n")
                    .disabled(model.needsSetup || Solo.current != nil)
            }
            CommandGroup(after: .newItem) {
                Button("Nueva pestaña") { model.newTab() }.keyboardShortcut("t").disabled(Solo.current != nil)
                // Con una sola pestaña, ⌘W sigue cerrando la ventana, como siempre.
                Button("Cerrar la pestaña") { model.closeTab(model.activeTab) }
                    .keyboardShortcut("w")
                    .disabled(model.tabs.count < 2)
            }
            CommandGroup(after: .textEditing) {
                Button("Buscar en el cuaderno…") { model.showSearch = true }
                    .keyboardShortcut("k")
                    .disabled(model.needsSetup || Solo.current != nil)
                // Solo en la copia de pruebas: escribe y cambia de página sola y apunta los tiempos en su diario.
                if TestMode.on {
                    Button("Medir fluidez (copia de pruebas)") { Bench.run(model) }
                    Button("Probar elegir varios bloques (copia de pruebas)") { Bench.pickTest(model) }
                }
            }
            CommandGroup(before: .sidebar) {
                Button("Mostrar u ocultar la barra lateral") {
                    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                Divider()
                Button("Atrás") { model.goBack() }
                    .keyboardShortcut("[")
                    .disabled(!model.canGoBack)
                Button("Adelante") { model.goForward() }
                    .keyboardShortcut("]")
                    .disabled(!model.canGoForward)
                Divider()
            }
            CommandMenu("Ir") {
                ForEach(Array(Self.sections.enumerated()), id: \.offset) { index, section in
                    Button(section.title) { model.route = section.route }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.control, .command])
                }
                .disabled(model.needsSetup || Solo.current != nil)
                Divider()
                Button("Pestaña siguiente") { model.stepTab(1) }
                    .keyboardShortcut(.tab, modifiers: .control)
                    .disabled(model.tabs.count < 2)
                Button("Pestaña anterior") { model.stepTab(-1) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                    .disabled(model.tabs.count < 2)
                Divider()
                ForEach(0..<9, id: \.self) { index in
                    Button("Pestaña \(index + 1)") { model.selectTab(index) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .disabled(index >= model.tabs.count)
                }
            }
            CommandGroup(replacing: .help) {
                Button("Abrir la carpeta de datos") {
                    if let r = model.store?.root { NSWorkspace.shared.activateFileViewerSelecting([r]) }
                }
            }
        }

        Settings {
            OptionsScreen()
                .environmentObject(model)
                .environmentObject(calendar)
                .environmentObject(links)
                .environmentObject(markets)
                .environmentObject(stickies)
                .environmentObject(news)
                .tint(Theme.green)
                .frame(width: 640, height: 620)
        }
    }
}

/// Deja la barra de la ventana limpia: sin el título repetido y sin la raya de debajo.
private struct WindowChrome: NSViewRepresentable {
    final class Probe: NSView {
        private var watch: NSKeyValueObservation?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            // SwiftUI vuelve a mostrar el título cada vez que cambia de pantalla: se vuelve a ocultar.
            watch = window?.observe(\.titleVisibility, options: [.new]) { window, _ in
                // En el mismo instante, no un momento después: si no, el título se llega a pintar y la barra da un salto.
                if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            }
        }
        func apply() {
            guard let window else { return }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }
}

/// La ventana de un programa aparte: solo el Calendario, la Prensa o las Inversiones, sin barra lateral ni pestañas.
struct SoloRoot: View {
    let kind: Solo
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.needsSetup {
                ContentUnavailableView("Abre antes AlvidiNote", systemImage: kind.symbol,
                                       description: Text("Este programa enseña la parte de \(kind.title) de AlvidiNote. Abre AlvidiNote una vez para elegir dónde se guardan tus cosas."))
            } else {
                switch kind {
                case .calendar: CalendarScreen()
                case .news: NewsScreen()
                case .invest: InvestScreen()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(NewsReaderHost())
        .background(WindowChrome())
        .alert("Algo no ha ido bien", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Vale", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// Ocupa todo el sitio que le dan y se lo da entero a lo de dentro, sin preguntarle nunca cuánto mide ni dónde quiere
/// alinearse. Un `.frame(maxWidth: .infinity)` sí lo pregunta (para colocarlo dentro del marco), y con una página
/// larga eso es medirla entera.
struct FillSpace: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 720, height: proposal.height ?? 520)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.needsSetup {
                WelcomeScreen()
            } else {
                NavigationSplitView {
                    Sidebar()
                        .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 360)
                } detail: {
                    // Una web de «Enlaces web» se abre a la derecha de lo que haya, sin salir de AlvidiNote.
                    WebPanelHost {
                        VStack(spacing: 0) {
                            if case .page(let id)? = model.route, !model.path(of: id).isEmpty { Breadcrumb(id: id) }
                            // La pantalla ocupa todo el sitio sin que nadie le pregunte cuánto mide: la ventana no tiene
                            // que medir la página entera (todos sus textos y tablas) para saber su tamaño mínimo o dónde
                            // alinearla. Eso se hacía al abrir cada página y en cada fotograma al deslizar o estirar.
                            FillSpace { detail }
                        }
                        .background(GeometryReader { geo in
                            Color.clear.onChange(of: geo.size.width, initial: true) { _, w in
                                if abs(LayoutMetrics.shared.detailWidth - w) > 1 { LayoutMetrics.shared.detailWidth = w }
                            }
                        })
                    }
                        .toolbar {
                            // Las flechas van en una vista aparte, sin nada que cambie aquí: así, al cambiar de página,
                            // la barra de la ventana no se rehace entera (solo se repintan las flechas y las pestañas).
                            ToolbarItem(placement: .navigation) { BackForward(forward: false) }
                            ToolbarItem(placement: .navigation) { BackForward(forward: true) }
                            // Las pestañas van en la propia barra de la ventana, en una sola fila (como en Notion).
                            ToolbarItem(placement: .navigation) { TabBar() }
                            // Empuja el menú ··· de cada pantalla al borde derecho.
                            ToolbarItem { Spacer() }
                        }
                }
                .background(WindowChrome())
                .sheet(isPresented: $model.showSearch) { SearchSheet().environmentObject(model) }
            }
        }
        // Lo que se arrastra desde una página, a la vista en toda la ventana (también sobre la barra lateral).
        .overlay(alignment: .topLeading) { BlockGhostView() }
        .sheet(item: $model.moving) { MoveSheet(id: $0.id).environmentObject(model) }
        .alert("Algo no ha ido bien", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Vale", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        ZStack {
                    switch model.route ?? .home {
                    case .home: HomeScreen()
                    case .archive: ArchiveScreen()
                    case .calendar: CalendarScreen()
                    case .links: LinksScreen(local: false)
                    case .localLinks: LinksScreen(local: true)
                    case .invest: InvestScreen()
                    case .notes: StickiesScreen()
                    case .news: NewsScreen()
                    case .settings: OptionsScreen()
                    // La barra de arriba de la página se queda al cambiar de página (ver PageHost).
                    case .page(let id): PageHost(id: id, store: model.store)
                    }
        }
        .modifier(NewsReaderHost())
    }
}

/// La flecha de atrás o la de adelante, en la barra de la ventana.
private struct BackForward: View {
    let forward: Bool
    @EnvironmentObject var model: AppModel

    var body: some View {
        if forward {
            Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!model.canGoForward)
                .help("Adelante (⌘])")
        } else {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoBack)
                .help("Atrás (⌘[)")
        }
    }
}

/// La franja naranja de la copia de pruebas. Va debajo de todo y ocupa su propio sitio, sin tapar nada
/// (puesta arriba se comía la barra de los paneles de la derecha).
private struct TestBanner: ViewModifier {
    func body(content: Content) -> some View {
        if TestMode.on {
            VStack(spacing: 0) {
                content
                Text("COPIA DE PRUEBAS · datos de ejemplo, no son los tuyos · puedes cerrarla")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(Color.orange)
            }
        } else {
            content
        }
    }
}
