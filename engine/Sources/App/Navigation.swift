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
        let h = host?.fittingSize.height ?? 100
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
        if y < rowHeight * 0.28 { return .before }
        if y > rowHeight * 0.72 { return .after }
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
