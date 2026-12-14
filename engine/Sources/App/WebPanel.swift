import SwiftUI
import WebKit

/// La web que se está viendo al lado, dentro de AlvidiNote. Solo existe mientras el panel está abierto:
/// cerrado, no hay navegador en memoria ni nada que frene.
@MainActor
final class WebPanelModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    @Published var title = ""
    @Published var host = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var loading = false
    private var watches: [NSKeyValueObservation] = []

    init(url: URL) {
        let config = WKWebViewConfiguration()
        // La copia de pruebas no guarda nada de lo que se visite.
        if TestMode.on { config.websiteDataStore = .nonPersistent() }
        // Las webs lo tratan como a Safari (si no, algunas enseñan una versión recortada).
        config.applicationNameForUserAgent = "Version/17.6 Safari/605.1.15"
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        // WebKit avisa de estos cambios en el hilo principal.
        let sync: @Sendable () -> Void = { [weak self] in Task { @MainActor [weak self] in self?.refresh() } }
        watches = [
            view.observe(\.title) { _, _ in sync() },
            view.observe(\.url) { _, _ in sync() },
            view.observe(\.canGoBack) { _, _ in sync() },
            view.observe(\.canGoForward) { _, _ in sync() },
            view.observe(\.isLoading) { _, _ in sync() }
        ]
        host = url.host?.replacingOccurrences(of: "www.", with: "") ?? ""
        view.load(URLRequest(url: url))
    }

    func load(_ url: URL) { view.load(URLRequest(url: url)) }

    private func refresh() {
        let name = view.title ?? ""
        let site = view.url?.host?.replacingOccurrences(of: "www.", with: "") ?? host
        if title != name { title = name }
        if host != site { host = site }
        if canGoBack != view.canGoBack { canGoBack = view.canGoBack }
        if canGoForward != view.canGoForward { canGoForward = view.canGoForward }
        if loading != view.isLoading { loading = view.isLoading }
    }

    /// La página que se está viendo ahora mismo (no la del enlace original), para mandarla al navegador.
    var current: URL? { view.url }

    /// Un enlace que quiere abrirse en ventana nueva se abre aquí mismo.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    /// Lo que no es una web (correo, teléfono, otra aplicación) se le pasa al sistema.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
        if ["http", "https", "about", "blob", "data"].contains(scheme) { return .allow }
        NSWorkspace.shared.open(url)
        return .cancel
    }
}

private struct WebSurface: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Una pestaña del panel: la web con la que se abrió.
struct WebTab: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// Los navegadores de las pestañas abiertas. Cada pestaña conserva el suyo mientras exista, así al volver a ella
/// está donde se dejó; al cerrarla, su navegador se suelta.
@MainActor
private final class WebSessions: ObservableObject {
    private var models: [UUID: WebPanelModel] = [:]

    func model(for tab: WebTab) -> WebPanelModel {
        if let known = models[tab.id] { return known }
        let made = WebPanelModel(url: tab.url)
        models[tab.id] = made
        return made
    }

    func prune(keeping ids: Set<UUID>) { models = models.filter { ids.contains($0.key) } }
}

/// El panel de la derecha: una barra pequeña, y la web; si hay más de una abierta, sus pestañas arriba.
struct WebPanel: View {
    @EnvironmentObject var links: LinkStore
    @StateObject private var sessions = WebSessions()

    var body: some View {
        let tab = links.webTabs.first { $0.id == links.webActive } ?? links.webTabs.last
        VStack(spacing: 0) {
            // Con más de una web abierta, sus pestañas van arriba del todo, como en un navegador.
            if links.webTabs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(links.webTabs) { item in
                            WebTabChip(web: sessions.model(for: item), selected: item.id == tab?.id,
                                       onSelect: { links.webActive = item.id }, onClose: { links.closeWeb(item.id) })
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 38)
                .background(Color.primary.opacity(0.04))
                Divider()
            }
            if let tab { WebPage(web: sessions.model(for: tab), fallback: tab.url).id(tab.id) }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: links.webTabs.map(\.id)) { _, ids in sessions.prune(keeping: Set(ids)) }
    }
}

/// Una pestaña: el nombre de la web y su ✕.
private struct WebTabChip: View {
    @ObservedObject var web: WebPanelModel
    let selected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            Text(web.title.isEmpty ? web.host : web.title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                .lineLimit(1).frame(maxWidth: 180, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).opacity(selected || hover ? 1 : 0).help("Cerrar esta pestaña")
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 27)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.green.opacity(0.28) : Color.primary.opacity(hover ? 0.10 : 0.05)))
        .foregroundStyle(selected ? .primary : .secondary)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hover = $0 }
    }
}

/// La barra y la web de una pestaña.
private struct WebPage: View {
    @EnvironmentObject var links: LinkStore
    @ObservedObject var web: WebPanelModel
    let fallback: URL

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                bar("chevron.left", "Atrás", enabled: web.canGoBack) { web.view.goBack() }
                bar("chevron.right", "Adelante", enabled: web.canGoForward) { web.view.goForward() }
                bar(web.loading ? "xmark" : "arrow.clockwise", web.loading ? "Parar" : "Recargar") {
                    if web.loading { web.view.stopLoading() } else { web.view.reload() }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(web.title.isEmpty ? web.host : web.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if !web.title.isEmpty { Text(web.host).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                Button {
                    NSWorkspace.shared.open(web.current ?? fallback)
                    Journal.log("Enlaces: manda la web de al lado al navegador")
                } label: {
                    Label("Abrir en tu navegador", systemImage: "safari").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("La abre en tu navegador de siempre, con tus sesiones y contraseñas")
                bar("xmark.circle.fill", links.webTabs.count > 1 ? "Cerrar el panel y todas sus pestañas" : "Cerrar") { links.closeWeb() }
            }
            .padding(.horizontal, 8).frame(height: 38)
            Divider()
            WebSurface(view: web.view)
        }
    }

    private func bar(_ symbol: String, _ help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(enabled ? .primary : .tertiary).disabled(!enabled).help(help)
    }
}

/// La raya entre el panel y lo demás. Es una vista de AppKit a propósito: así el cursor de «estirar» sale siempre
/// (la web de al lado y la página de la izquierda ponen cada una su cursor y se lo quitaban a una raya de SwiftUI).
struct WebDivider: NSViewRepresentable {
    var onStart: () -> Void
    var onDrag: (CGFloat) -> Void

    final class Handle: NSView {
        var onStart: () -> Void = {}
        var onDrag: (CGFloat) -> Void = { _ in }
        private var startX: CGFloat = 0

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { startX = event.locationInWindow.x; onStart() }
        override func mouseDragged(with event: NSEvent) { onDrag(event.locationInWindow.x - startX) }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            NSRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height).fill()
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.onStart = onStart; view.onDrag = onDrag }
}

/// Pone el panel de la web a la derecha de lo que haya, con una raya que se arrastra para darle más o menos sitio.
struct WebPanelHost<Content: View>: View {
    @EnvironmentObject var links: LinkStore
    @AppStorage("webAncho") private var stored = 720.0
    @State private var dragBase = 720.0
    /// El ancho total disponible. Solo se apunta con el panel abierto: cerrado, estirar la ventana no repinta nada de aquí.
    @State private var total: CGFloat = 0
    @ViewBuilder var content: Content

    /// El panel mide lo que se le haya dado, sin dejar nunca a la izquierda menos de 380 puntos.
    private var width: CGFloat { min(max(360, CGFloat(stored)), max(320, total - 380)) }

    var body: some View {
        HStack(spacing: 0) {
            content.frame(minWidth: 0, idealWidth: 720, maxWidth: .infinity, minHeight: 0, idealHeight: 520, maxHeight: .infinity)
            if links.browsing {
                WebDivider(onStart: { dragBase = Double(width) },
                           onDrag: { dx in stored = Double(min(max(360, CGFloat(dragBase) - dx), max(320, total - 380))) })
                    .frame(width: 13)
                WebPanel().frame(width: width)
            }
        }
        .background(GeometryReader { geo in
            Color.clear
                .onChange(of: geo.size.width) { _, now in if links.browsing { total = now } }
                .onChange(of: links.browsing, initial: true) { _, open in if open { total = geo.size.width } }
        })
    }
}
