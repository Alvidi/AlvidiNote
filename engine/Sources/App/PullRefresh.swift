import SwiftUI

// MARK: - Tirar hacia abajo para recargar
//
// Con dos dedos en el trackpad, estando arriba del todo: se tira hacia abajo, aparece el aviso y al soltar se
// actualiza lo que viene de internet. El gesto lo detecta el repartidor de desplazamientos (ScrollRouter), que
// ya ve pasar todos los eventos; aquí solo se guarda qué hay que recargar y se pinta el aviso.

@MainActor
final class PullRefresh: ObservableObject {
    static let shared = PullRefresh()

    /// Se ha tirado lo bastante: si se suelta ahora, se recarga.
    @Published var armed = false
    @Published private(set) var refreshing = false

    private var owner: String?
    private var handler: (@MainActor () async -> Void)?
    var isActive: Bool { handler != nil && !refreshing }

    func attach(_ id: String, _ action: @escaping @MainActor () async -> Void) {
        owner = id
        handler = action
    }

    func detach(_ id: String) {
        guard owner == id else { return }
        owner = nil
        handler = nil
        armed = false
    }

    func fire() {
        guard let handler, !refreshing else { return }
        refreshing = true
        Task {
            let started = Date()
            await handler()
            // El aviso se queda un instante aunque la recarga sea inmediata, para que se vea que ha pasado algo.
            let rest = 0.6 - Date().timeIntervalSince(started)
            if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
            refreshing = false
        }
    }
}

private struct PullToRefresh: ViewModifier {
    let id: String
    let action: @MainActor () async -> Void
    @ObservedObject private var pull = PullRefresh.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if pull.armed || pull.refreshing {
                    HStack(spacing: 8) {
                        if pull.refreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.down").font(.caption.weight(.bold)) }
                        Text(pull.refreshing ? "Actualizando…" : "Suelta para actualizar").font(.callout)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: pull.armed || pull.refreshing)
            .onAppear { pull.attach(id, action) }
            .onDisappear { pull.detach(id) }
    }
}

extension View {
    /// Esta pantalla se recarga tirando hacia abajo con el trackpad.
    func pullToRefresh(_ id: String, _ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(PullToRefresh(id: id, action: action))
    }
}
