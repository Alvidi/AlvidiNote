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

/// El panel de la derecha: una barra pequeña y la web debajo.
struct WebPanel: View {
    @EnvironmentObject var links: LinkStore
    @StateObject private var web: WebPanelModel
    let url: URL

    init(url: URL) {
        self.url = url
        _web = StateObject(wrappedValue: WebPanelModel(url: url))
    }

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
                    if let now = web.current ?? Optional(url) { NSWorkspace.shared.open(now) }
                    Journal.log("Enlaces: manda la web de al lado al navegador")
                } label: {
                    Label("Abrir en tu navegador", systemImage: "safari").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("La abre en tu navegador de siempre, con tus sesiones y contraseñas")
                bar("xmark.circle.fill", "Cerrar") { links.browsing = nil }
            }
            .padding(.horizontal, 8).frame(height: 38)
            Divider()
            WebSurface(view: web.view)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // Otro enlace pulsado con el panel ya abierto: se carga en el mismo panel.
        .onChange(of: url) { _, now in web.load(now) }
    }

    private func bar(_ symbol: String, _ help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(enabled ? .primary : .tertiary).disabled(!enabled).help(help)
    }
}

/// Pone el panel de la web a la derecha de lo que haya, con una raya que se arrastra para darle más o menos sitio.
struct WebPanelHost<Content: View>: View {
    @EnvironmentObject var links: LinkStore
    @AppStorage("webAncho") private var stored = 620.0
    @State private var dragStart: Double?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            // Lo de la izquierda nunca se queda con menos de 360 puntos.
            content.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            if let url = links.browsing {
                let width = min(max(360, stored), 1600)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
                    .overlay(Color.clear.frame(width: 9).contentShape(Rectangle())
                        .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let base = dragStart ?? width
                                if dragStart == nil { dragStart = width }
                                stored = min(max(360, base - value.translation.width), 1600)
                            }
                            .onEnded { _ in dragStart = nil }))
                WebPanel(url: url).frame(minWidth: 300, idealWidth: width, maxWidth: width)
                    .layoutPriority(-1)
            }
        }
    }
}
