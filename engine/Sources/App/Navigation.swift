import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Desplazamiento horizontal que deja pasar el scroll vertical a la página

/// NSScrollView que solo se desplaza en horizontal: los gestos verticales (rueda, trackpad) se los pasa
/// a la página, así no te quedas «atascado» al hacer scroll encima de una tabla o un tablero.
final class PassScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// El contenido de una zona con desplazamiento horizontal. Recuerda cuánto mide: medir una tabla entera es caro
/// y SwiftUI lo pregunta varias veces seguidas. Se olvida en cuanto el contenido cambia de tamaño.
final class FitHostingView: NSHostingView<AnyView> {
    var fit: CGSize?
    override func invalidateIntrinsicContentSize() {
        fit = nil
        super.invalidateIntrinsicContentSize()
    }
}

struct HScroll<Content: View>: NSViewRepresentable {
    @EnvironmentObject var model: AppModel
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> PassScrollView {
        let sv = PassScrollView()
        sv.hasHorizontalScroller = true
        sv.hasVerticalScroller = false
        // La barra se ve siempre que haya algo fuera de la vista: así se sabe que se puede deslizar.
        sv.autohidesScrollers = true
        sv.scrollerStyle = .legacy
        sv.drawsBackground = false
        sv.verticalScrollElasticity = .none
        sv.horizontalScrollElasticity = .automatic
        let host = FitHostingView(rootView: Self.wrap(content(), model))
        // Solo su tamaño «ideal»: el mínimo y el máximo obligaban a medir la tabla entera dos veces más al abrirla.
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        sv.documentView = host
        let clip = sv.contentView
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            host.topAnchor.constraint(equalTo: clip.topAnchor),
            host.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
        ])
        return sv
    }

    func updateNSView(_ sv: PassScrollView, context: Context) {
        if let host = sv.documentView as? FitHostingView {
            host.rootView = Self.wrap(content(), model)
            host.fit = nil
        }
        if sv.scrollerStyle != .legacy { sv.scrollerStyle = .legacy }
    }

    /// Pegado a la izquierda: si la tabla es más estrecha que la página no se queda centrada.
    private static func wrap(_ content: Content, _ model: AppModel) -> AnyView {
        AnyView(content.frame(maxWidth: .infinity, alignment: .leading).environmentObject(model))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView sv: PassScrollView, context: Context) -> CGSize? {
        let host = sv.documentView as? FitHostingView
        // Hueco para la barra de desplazamiento horizontal, para que no tape la última línea.
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: sv.scrollerStyle)
        let fit = host?.fit ?? host?.fittingSize ?? CGSize(width: 600, height: 100)
        host?.fit = fit
        return CGSize(width: proposal.width ?? fit.width, height: fit.height + max(scroller, 12))
    }
}

// MARK: - Arrastrar páginas en la barra lateral

enum DropZone { case before, inside, after }

struct SidebarDrop: Equatable {
    let id: String
    let zone: DropZone
}

/// El ancho de la zona de contenido, para que las pestañas se estrechen cuando la ventana encoge.
final class LayoutMetrics: ObservableObject {
    static let shared = LayoutMetrics()
    @Published var detailWidth: CGFloat = 900
}

struct TabBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var metrics = LayoutMetrics.shared

    /// Lo que queda para las pestañas quitando flechas, «+» y los botones de la derecha.
    private var tabWidth: CGFloat {
        let room = metrics.detailWidth - 250
        return min(190, max(46, room / CGFloat(max(model.tabs.count, 1))))
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.tabs.enumerated()), id: \.offset) { index, route in
                TabItem(index: index, route: route, width: tabWidth)
            }
            Button { model.newTab() } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Nueva pestaña (⌘T)")
        }
        .padding(.leading, 6)
    }
}

private struct TabItem: View {
    let index: Int
    let route: Route
    let width: CGFloat
    @EnvironmentObject var model: AppModel
    @State private var hover = false

    var body: some View {
        let label = model.label(for: route)
        let active = index == model.activeTab
        HStack(spacing: 6) {
            if let emoji = label.emoji { Text(emoji).font(.system(size: 12)) }
            else { Image(systemName: label.symbol).font(.system(size: 11)).foregroundStyle(.secondary) }
            Text(label.title).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
            // Cuando la pestaña es muy estrecha, la «x» solo sale al pasar el ratón.
            if model.tabs.count > 1, width > 80 || hover {
                TabClose { model.closeTab(index) }
                    .opacity(hover || active ? 1 : 0)
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        // Con muchas pestañas, o con la ventana estrecha, se encogen hasta quedarse en el icono (como en Notion).
        .frame(width: width, height: 28)
        .foregroundStyle(active ? Color.primary : Color.secondary)
        // Cuadradas y pegadas, con una raya entre una y otra; la abierta se ve más clara (como en Notion).
        .background(RoundedRectangle(cornerRadius: 3).fill(active ? Color.primary.opacity(0.14) : (hover ? Color.primary.opacity(0.06) : Color.clear)))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1).padding(.vertical, 5) }
        .pressGlow(3)
        .contentShape(Rectangle())
        .onTapGesture { model.selectTab(index) }
        .onHover { hover = $0 }
    }
}

/// La «x» de una pestaña: pequeña a la vista, pero con una zona amplia para acertar a la primera.
private struct TabClose: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hover ? Color.primary : Color.secondary)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hover ? 0.16 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Cerrar pestaña")
    }
}

/// La ruta hasta la página: cada tramo lleva a esa página.
struct Breadcrumb: View {
    let id: String
    @EnvironmentObject var model: AppModel

    var body: some View {
        let trail = model.path(of: id) + (model.byId[id].map { [$0] } ?? [])
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(trail.enumerated()), id: \.element.id) { i, page in
                    if i > 0 { Text("/").foregroundStyle(.tertiary) }
                    Button { model.route = .page(page.id) } label: {
                        HStack(spacing: 5) {
                            PageIcon(meta: page, size: 12)
                            Text(page.displayTitle).lineLimit(1)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(i == trail.count - 1 ? Color.primary : Color.secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
    }
}
