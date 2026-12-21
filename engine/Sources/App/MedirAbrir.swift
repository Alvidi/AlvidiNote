import AppKit

/// Solo en una copia de pruebas abierta con «-medirAbrir YES» (lo hace «Medir abrir.command»): abre ella sola, varias
/// veces, las páginas que dice «datos de prueba/.medir-paginas» (un id por línea) y apunta en su diario cuánto tarda
/// cada una en verse. Al acabar se cierra. No toca nada fuera de su carpeta de datos.
@MainActor
enum OpenBench {
    private static var activity: NSObjectProtocol?

    static func startIfAsked(_ model: AppModel) {
        guard TestMode.on, UserDefaults.standard.bool(forKey: "medirAbrir") else { return }
        let list = (try? String(contentsOf: TestMode.dataDir.appendingPathComponent(".medir-paginas"), encoding: .utf8)) ?? ""
        let ids = list.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        // Abierta por detrás de otras ventanas, macOS la frena (App Nap y núcleos lentos) y las medidas salen el doble
        // o el triple según lo tapada que esté. Mientras mide, que vaya como una app que se está usando.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Medir abrir")
        Task { @MainActor in
            // Que acabe de arrancar del todo (Inicio pintado, barra lateral, iconos) antes de empezar a medir.
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let found = ids.filter { model.byId[$0] != nil }
            let seen = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
            Journal.log("Medir abrir: empieza (\(found.count) de \(ids.count) páginas, 3 vueltas; ventana \(seen ? "a la vista" : "tapada"))")
            for round in 1...3 {
                Journal.log("Medir abrir: vuelta \(round)")
                for id in found {
                    model.route = .page(id)
                    try? await Task.sleep(nanoseconds: 1_300_000_000)
                }
                model.route = .home
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            Journal.log("Medir abrir: termina")
            try? await Task.sleep(nanoseconds: 600_000_000)
            NSApp.terminate(nil)
        }
    }
}
