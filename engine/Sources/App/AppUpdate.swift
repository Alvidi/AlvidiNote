import SwiftUI
import AppKit

/// Avisa cuando han puesto una versión nueva de la app encima de la que está abierta.
///
/// «Instalar lo probado.command --dejar-abierta» cambia el programa sin cerrarlo: lo abierto sigue funcionando con la
/// versión de antes hasta que se reinicia. Aquí se mira de vez en cuando si el programa del disco ya no es el que
/// arrancó y, si es así, sale una franja amarilla abajo con «Reiniciar». Reiniciar guarda lo pendiente (como ⌘Q)
/// y vuelve a abrir la app, ya nueva.
@MainActor
final class AppUpdate: ObservableObject {
    static let shared = AppUpdate(executable: Bundle.main.executablePath)

    /// Hay una versión nueva lista: sale la franja.
    @Published private(set) var ready = false

    private let executable: String?
    private let launched: String
    private var lastSeen: String
    private var timer: Timer?

    init(executable: String?) {
        self.executable = executable
        launched = Self.stamp(executable)
        lastSeen = launched
    }

    /// La huella del programa en el disco: tamaño, fecha y número de archivo. Cambia con cada instalación,
    /// también al «Volver a la app anterior». Vacía si ahora mismo no está (a mitad de cambiarlo).
    nonisolated static func stamp(_ path: String?) -> String {
        guard let path, let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return "" }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let node = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return "\(size)-\(Int(date * 1000))-\(node)"
    }

    /// Empieza a mirar: cada pocos segundos (mirar es leer la fecha de un archivo, no cuesta nada) y al volver a la app.
    func start() {
        guard timer == nil, !launched.isEmpty else { return }
        let timer = Timer(timeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { AppUpdate.shared.check() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppUpdate.shared.check() }
        }
    }

    /// Una mirada. Solo avisa cuando el programa nuevo está entero: la misma huella nueva dos veces seguidas
    /// (una instalación a medias no cuenta).
    func check() {
        guard !ready else { return }
        let now = Self.stamp(executable)
        defer { lastSeen = now }
        guard !now.isEmpty, now != launched, now == lastSeen else { return }
        ready = true
        guard self === Self.shared else { return }
        timer?.invalidate()
        timer = nil
        Journal.log("Hay una versión nueva instalada: se avisa para reiniciar")
        // Calendario, Prensa e Inversiones aparte se rehacen ya con la nueva (si están abiertos, avisarán también).
        if Solo.current == nil, !TestMode.on { SoloApps.shared.refreshIfStale() }
    }

    /// Cierra como ⌘Q (lo pendiente se guarda) y, en cuanto ha terminado de cerrarse, vuelve a abrir la app.
    func restart() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // «-n»: Calendario, Prensa e Inversiones aparte son el mismo programa para macOS; sin él, podría limitarse a
        // traer al frente uno de ellos en vez de abrir este. La copia de pruebas se vuelve a abrir detrás («-g»), como
        // al probar: nunca se pone delante de lo que se está haciendo.
        let open = TestMode.on ? "/usr/bin/open -g -n" : "/usr/bin/open -n"
        task.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec \(open) \"$0\"",
                          Bundle.main.bundlePath, String(getpid())]
        do {
            try task.run()
        } catch {
            Journal.log("ERROR al reiniciar para la versión nueva: \(error.localizedDescription)")
            return
        }
        Journal.log("Reiniciar para estrenar la versión nueva")
        NSApp.terminate(nil)
    }
}

/// La franja amarilla de «hay versión nueva», abajo del todo y de lado a lado.
struct UpdateBanner: ViewModifier {
    @ObservedObject private var update = AppUpdate.shared

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if update.ready {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold))
                    Text("Hay una versión nueva de \(Solo.current?.title ?? "AlvidiNote")").font(.system(size: 13, weight: .semibold))
                    Text("Lo que tengas escrito se guarda al reiniciar.").font(.system(size: 12)).opacity(0.7)
                    Spacer(minLength: 12)
                    Button { update.restart() } label: {
                        Text("Reiniciar").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(Color.black.opacity(0.8), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(Theme.yellow)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: update.ready)
    }
}
