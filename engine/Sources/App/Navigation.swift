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

struct HScroll<Content: View>: NSViewRepresentable {
    @EnvironmentObject var model: AppModel
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> PassScrollView {
        let sv = PassScrollView()
        sv.hasHorizontalScroller = true
        sv.hasVerticalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.drawsBackground = false
        sv.verticalScrollElasticity = .none
        sv.horizontalScrollElasticity = .automatic
        let host = NSHostingView(rootView: AnyView(content().environmentObject(model)))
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
        (sv.documentView as? NSHostingView<AnyView>)?.rootView = AnyView(content().environmentObject(model))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView sv: PassScrollView, context: Context) -> CGSize? {
        let host = sv.documentView as? NSHostingView<AnyView>
        // Hueco para la barra de desplazamiento horizontal, para que no tape la última línea.
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: sv.scrollerStyle)
        let h = (host?.fittingSize.height ?? 100) + max(scroller, 12)
        return CGSize(width: proposal.width ?? host?.fittingSize.width ?? 600, height: h)
    }
}

// MARK: - Arrastrar páginas en la barra lateral

enum DropZone { case before, inside, after }

struct SidebarDrop: Equatable {
    let id: String
    let zone: DropZone
}

/// Decide si al soltar la página va encima, dentro o debajo de la fila, según la altura del puntero.
struct RowDropDelegate: DropDelegate {
    let page: PageMeta
    let model: AppModel
    var rowHeight: CGFloat = 26

    private func zone(_ info: DropInfo) -> DropZone {
        let y = info.location.y
        if page.isDatabase { return y < rowHeight / 2 ? .before : .after }
        if y < rowHeight * 0.34 { return .before }
        if y > rowHeight * 0.66 { return .after }
        return .inside
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragging = model.dragging else { return false }
        return dragging != page.id && !model.isDescendant(page.id, of: dragging)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        let d = SidebarDrop(id: page.id, zone: zone(info))
        if model.dropTarget != d { model.dropTarget = d }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.id == page.id { model.dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { model.dropTarget = nil; model.dragging = nil }
        guard let dragging = model.dragging, validateDrop(info: info) else { return false }
        withAnimation(.easeOut(duration: 0.18)) { model.place(dragging, relativeTo: page.id, zone: zone(info)) }
        return true
    }
}

// MARK: - Pestañas y ruta de la página (como en Notion)

struct TabBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.tabs.enumerated()), id: \.offset) { index, route in
                TabItem(index: index, route: route)
            }
            Button { model.newTab() } label: {
                Image(systemName: "plus").frame(width: 34, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Nueva pestaña (⌘T)")
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .background(Color.black.opacity(0.18))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1) }
    }
}

private struct TabItem: View {
    let index: Int
    let route: Route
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
            if model.tabs.count > 1 {
                Button { model.closeTab(index) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .opacity(hover || active ? 1 : 0)
                    .help("Cerrar pestaña")
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 90, maxWidth: 200, maxHeight: .infinity)
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .background(active ? Color.primary.opacity(0.09) : (hover ? Color.primary.opacity(0.04) : Color.clear))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.selectTab(index) }
        .onHover { hover = $0 }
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


// MARK: - Menú «···» de arriba a la derecha (como en Notion): cómo se ve esta pantalla

/// En las pantallas que no son páginas, el menú solo lleva la opción de ancho.
struct WidthButton: View {
    @Binding var wide: Bool

    var body: some View {
        Menu {
            Toggle(isOn: $wide) { Label("Ancho completo", systemImage: "arrow.left.and.right") }
        } label: {
            Label("Más", systemImage: "ellipsis.circle")
        }
        .help("Opciones de esta pantalla")
    }
}
