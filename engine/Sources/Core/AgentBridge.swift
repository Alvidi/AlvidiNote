// Buzón entre los agentes y la app abierta.
// El calendario, las notas rápidas y los enlaces los lleva la app (es la que tiene el permiso del calendario
// del Mac y la que los enseña). Un agente deja aquí su petición en un archivo, la app la atiende y deja la
// respuesta en otro. Así no hace falta tocar la ventana, y lo pedido aparece en pantalla al momento.
import Foundation

enum AgentBridge {
    static let launchFlag = "--por-agente"
    static func inbox(_ root: URL) -> URL { root.appendingPathComponent(".agentes/pedir", isDirectory: true) }
    static func outbox(_ root: URL) -> URL { root.appendingPathComponent(".agentes/hecho", isDirectory: true) }

    /// Pide algo a la app y espera su respuesta. `queueable`: si la app no contesta, la petición se queda
    /// en la bandeja y se hará sola cuando se abra (vale para crear cosas, no para leer).
    static func ask(root: URL, op: String, args: [String: Any], queueable: Bool) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: inbox(root), withIntermediateDirectories: true)
        try fm.createDirectory(at: outbox(root), withIntermediateDirectories: true)
        let id = UUID().uuidString
        let request = inbox(root).appendingPathComponent(id + ".json")
        let answer = outbox(root).appendingPathComponent(id + ".json")
        let body: [String: Any] = ["id": id, "op": op, "args": args]
        try JSONSerialization.data(withJSONObject: body).write(to: request, options: .atomic)

        let start = Date()
        var launched = false
        while Date().timeIntervalSince(start) < 25 {
            if let data = try? Data(contentsOf: answer), let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                try? fm.removeItem(at: answer)
                let text = reply["text"] as? String ?? ""
                if reply["ok"] as? Bool == true { return text }
                throw StoreError(text)
            }
            // Si la app no contesta enseguida es que está cerrada: se abre sola, por detrás, sin quitar el foco.
            if !launched, Date().timeIntervalSince(start) > 2 {
                launched = true
                openApp()
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
        if queueable {
            return "AlvidiNote no está abierta ahora mismo. Queda apuntado en la bandeja y se hará solo en cuanto se abra la app. No repitas la llamada: se duplicaría."
        }
        try? fm.removeItem(at: request)
        throw StoreError("AlvidiNote no responde (seguramente está cerrada). Pide al usuario que abra la app y vuelve a intentarlo.")
    }

    private static func openApp() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // -g: sin traerla al frente; -j: oculta. La marca le dice a la app que la ha abierto un agente,
        // para que se vuelva a cerrar sola cuando termine (si ya estaba abierta, esto no cambia nada).
        process.arguments = ["-g", "-j", bundle.path, "--args", AgentBridge.launchFlag]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

/// Fechas tal como las escribe un agente: «2027-03-20» (día entero) o «2027-03-20T19:00» (con hora, la del Mac).
enum AgentDate {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = format
        return f
    }
    private static let timed = ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"].map(formatter)
    private static let dayOnly = formatter("yyyy-MM-dd")
    private static let dayOut = formatter("yyyy-MM-dd")
    private static let timeOut = formatter("HH:mm")

    static func parse(_ raw: String) -> (date: Date, hasTime: Bool)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count == 10, let d = dayOnly.date(from: text) { return (d, false) }
        for f in timed { if let d = f.date(from: text) { return (d, true) } }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: text) { return (d, true) }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: text) { return (d, true) }
        return nil
    }

    static func day(_ date: Date) -> String { dayOut.string(from: date) }
    /// «Hoy es sábado 2026-12-05, 12:40.»: lo que necesita un agente para entender «el martes» o «mañana».
    static func today() -> String {
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "es_ES")
        weekday.dateFormat = "EEEE"
        let now = Date()
        return "Hoy es \(weekday.string(from: now)) \(day(now)), \(time(now)) (hora del Mac del usuario)."
    }
    static func time(_ date: Date) -> String { timeOut.string(from: date) }
    static let help = "Usa «2027-03-20» para un día entero o «2027-03-20T19:00» para una hora concreta."
}
