import SwiftUI
import AppKit

/// Calendario, Prensa e Inversiones pueden tener, además, su propio programa: un icono aparte que abre solo esa parte.
/// No es otro programa distinto: es una copia de este mismo, marcada para enseñar una sola sección.
/// Comparte la carpeta de datos, los ajustes y los permisos, así que lo que se cambia en uno se ve en el otro.
enum Solo: String, CaseIterable {
    case calendar, news, invest

    /// Qué sección enseña este programa, si es uno de los de «solo una parte». En AlvidiNote normal, nada.
    static let current: Solo? = (Bundle.main.object(forInfoDictionaryKey: "AlvidiNoteSolo") as? String).flatMap(Solo.init(rawValue:))

    var title: String {
        switch self {
        case .calendar: return "Calendario"
        case .news: return "Prensa"
        case .invest: return "Inversiones"
        }
    }
    var symbol: String {
        switch self {
        case .calendar: return "calendar"
        case .news: return "newspaper"
        case .invest: return "chart.line.uptrend.xyaxis"
        }
    }
}

/// Crea, actualiza y quita esos programas. Solo lo usa el AlvidiNote principal.
@MainActor
final class SoloApps: ObservableObject {
    static let shared = SoloApps()
    @Published private(set) var installed: Set<Solo> = []
    @Published private(set) var busy: Solo?
    @Published var error: String?

    /// Van junto a AlvidiNote, en su misma carpeta.
    func url(_ kind: Solo) -> URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(kind.title + ".app", isDirectory: true)
    }

    private static func info(_ app: URL) -> [String: Any]? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    /// Solo cuenta como nuestro el que lleva nuestra marca: nunca se toca un programa ajeno que se llame igual.
    private static func isOurs(_ app: URL) -> Bool { info(app)?["AlvidiNoteSolo"] is String }

    /// Una huella del programa principal, para saber si la copia se ha quedado antigua.
    private static var stamp: String {
        guard let exe = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: exe.path) else { return "" }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int(date))"
    }

    func scan() {
        let found = Set(Solo.allCases.filter { Self.isOurs(url($0)) })
        if found != installed { installed = found }
    }

    /// Al abrir AlvidiNote: si el programa ha cambiado (una versión nueva), las copias se rehacen solas.
    func refreshIfStale() {
        scan()
        let now = Self.stamp
        for kind in installed where (Self.info(url(kind))?["AlvidiNoteOrigen"] as? String) != now {
            Task { await build(kind, open: false) }
        }
    }

    func build(_ kind: Solo, open: Bool) async {
        let destination = url(kind)
        if FileManager.default.fileExists(atPath: destination.path), !Self.isOurs(destination) {
            error = "En esta carpeta ya hay otra cosa llamada «\(destination.lastPathComponent)». Cámbiale el nombre o muévela y vuelve a probar."
            return
        }
        busy = kind
        defer { busy = nil }
        let source = Bundle.main.bundleURL
        let stamp = Self.stamp
        // El dibujo del icono se prepara aquí; copiar y firmar va fuera del hilo principal.
        let icons = Self.iconFiles(kind)
        let failure = await Task.detached(priority: .userInitiated) { () -> String? in
            do { try Self.make(kind, from: source, to: destination, stamp: stamp, icons: icons); return nil }
            catch { return error.localizedDescription }
        }.value
        scan()
        if let failure {
            error = "No se ha podido crear el programa «\(kind.title)»: \(failure)"
            Journal.log("ERROR al crear el programa aparte de \(kind.title): \(failure)")
            return
        }
        Journal.log("Programa aparte al día: \(kind.title)")
        if open { self.open(kind) }
    }

    func open(_ kind: Solo) { Self.launch(url(kind)) }

    /// Abre un programa de la familia, o lo trae al frente si ya está abierto. Como todos son «el mismo programa»
    /// para macOS, hay que pedirle expresamente uno nuevo: si no, se limita a traer al frente el que ya hay.
    private static func launch(_ app: URL) {
        let target = app.standardizedFileURL.path
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == target }) {
            running.activate()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    func reveal(_ kind: Solo) { NSWorkspace.shared.activateFileViewerSelecting([url(kind)]) }

    /// Lo manda a la Papelera (se puede recuperar). Tus datos no se tocan: viven en AlvidiNote.
    func remove(_ kind: Solo) {
        let app = url(kind)
        guard Self.isOurs(app) else { scan(); return }
        do { try FileManager.default.trashItem(at: app, resultingItemURL: nil) }
        catch { self.error = "No se ha podido quitar: \(error.localizedDescription)" }
        scan()
    }

    /// Desde uno de los programas aparte: trae AlvidiNote al frente.
    static func openMain() {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "AlvidiNotePrincipal") as? String,
              FileManager.default.fileExists(atPath: path) else { return }
        launch(URL(fileURLWithPath: path))
    }

    // MARK: Fabricación

    private nonisolated static func make(_ kind: Solo, from source: URL, to destination: URL, stamp: String, icons: [String: Data]) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("alvidinote-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let app = work.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        try fm.copyItem(at: source, to: app)
        try? fm.removeItem(at: app.appendingPathComponent("Contents/_CodeSignature"))

        // La ficha: su nombre, qué sección enseña y de qué AlvidiNote ha salido.
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        plist["CFBundleName"] = kind.title
        plist["CFBundleDisplayName"] = kind.title
        plist["AlvidiNoteSolo"] = kind.rawValue
        plist["AlvidiNoteOrigen"] = stamp
        plist["AlvidiNotePrincipal"] = source.path
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)

        // Su icono.
        let iconset = work.appendingPathComponent("icono.iconset", isDirectory: true)
        try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
        for (name, data) in icons { try data.write(to: iconset.appendingPathComponent(name)) }
        let icns = app.appendingPathComponent("Contents/Resources/AppIcon.icns")
        if run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", icns.path]) != 0 {
            // Sin icono propio se queda con el de AlvidiNote: mejor eso que no tener programa.
        }

        // La misma firma que AlvidiNote, para que macOS lo trate como el mismo programa y no vuelva a pedir permisos.
        let id = Bundle.main.bundleIdentifier ?? "com.alvidinote.app"
        if run("/usr/bin/codesign", ["--force", "--sign", "AlvidiNote Local", "--identifier", id, app.path]) != 0,
           run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", id, app.path]) != 0 {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "no se ha podido firmar la copia"])
        }

        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: app, to: destination)
    }

    @discardableResult
    private nonisolated static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    // MARK: Icono

    /// Las imágenes que pide macOS para un icono, cada una con su nombre.
    private static func iconFiles(_ kind: Solo) -> [String: Data] {
        var files: [String: Data] = [:]
        for points in [16, 32, 128, 256, 512] {
            if let data = icon(kind, pixels: points) { files["icon_\(points)x\(points).png"] = data }
            if let data = icon(kind, pixels: points * 2) { files["icon_\(points)x\(points)@2x.png"] = data }
        }
        return files
    }

    /// De la misma familia que el libro de AlvidiNote: fondo verde oscuro, la pieza en amarillo con su «A» y un toque rojo.
    /// El calendario es una hoja con sus dos anillas; la prensa, un periódico con la «A» de cabecera; las inversiones, unas barras que suben.
    private static func icon(_ kind: Solo, pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let side = CGFloat(pixels)
        let dark = Theme.hex(0x213D34), yellow = Theme.yellowNS, red = Theme.redNS

        // Las medidas van de 0 a 1, con el origen abajo a la izquierda.
        func block(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ radius: CGFloat, _ color: NSColor) {
            let path = NSBezierPath(roundedRect: NSRect(x: x0 * side, y: y0 * side, width: (x1 - x0) * side, height: (y1 - y0) * side),
                                    xRadius: radius * side, yRadius: radius * side)
            if color === yellow {
                // Las piezas amarillas llevan el mismo relieve que el libro: más claras arriba, más tostadas abajo.
                NSGradient(starting: Theme.hex(0xF2C04E), ending: Theme.hex(0xD69E22))?.draw(in: path, angle: -90)
            } else {
                color.setFill()
                path.fill()
            }
        }
        func letter(centerX: CGFloat, centerY: CGFloat, size: CGFloat) {
            let font = NSFont(name: "Georgia-Bold", size: size * side) ?? NSFont.boldSystemFont(ofSize: size * side)
            let text = NSAttributedString(string: "A", attributes: [.font: font, .foregroundColor: dark])
            let width = text.size().width
            let baseline = centerY * side - font.capHeight / 2
            text.draw(at: NSPoint(x: centerX * side - width / 2, y: baseline + font.descender))
        }

        // El fondo, como el de AlvidiNote: verde con algo de volumen, la mitad de arriba un punto más clara y un borde fino de luz.
        let frame = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
        let shape = NSBezierPath(roundedRect: frame, xRadius: frame.width * 0.225, yRadius: frame.width * 0.225)
        NSGradient(starting: Theme.hex(0x3F5E52), ending: Theme.hex(0x1D352D))?.draw(in: shape, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.white.withAlphaComponent(0.045).setFill()
        NSRect(x: frame.minX, y: frame.midY, width: frame.width, height: frame.height / 2).fill(using: .sourceOver)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.10).setStroke()
        let rim = NSBezierPath(roundedRect: frame.insetBy(dx: side * 0.002, dy: side * 0.002), xRadius: frame.width * 0.223, yRadius: frame.width * 0.223)
        rim.lineWidth = max(1, side * 0.004)
        rim.stroke()

        switch kind {
        case .calendar:
            block(0.24, 0.22, 0.76, 0.74, 0.07, yellow)
            block(0.24, 0.605, 0.76, 0.625, 0, dark)
            for x in [0.37, 0.63] as [CGFloat] {
                block(x - 0.036, 0.675, x + 0.036, 0.815, 0.036, dark)
                block(x - 0.022, 0.69, x + 0.022, 0.80, 0.022, red)
            }
            letter(centerX: 0.5, centerY: 0.41, size: 0.36)
        case .news:
            block(0.20, 0.24, 0.285, 0.70, 0.03, yellow)
            block(0.305, 0.22, 0.80, 0.78, 0.06, yellow)
            letter(centerX: 0.435, centerY: 0.655, size: 0.25)
            for y in [0.71, 0.655, 0.60] as [CGFloat] { block(0.565, y - 0.014, 0.745, y + 0.014, 0.014, dark) }
            for y in [0.505, 0.45] as [CGFloat] { block(0.36, y - 0.014, 0.745, y + 0.014, 0.014, dark) }
            block(0.36, 0.27, 0.52, 0.40, 0.018, red)
            for y in [0.386, 0.335, 0.284] as [CGFloat] { block(0.56, y - 0.014, 0.745, y + 0.014, 0.014, dark) }
        case .invest:
            // Una ficha con la «A» y unas barras que suben; la más alta, en rojo.
            block(0.22, 0.22, 0.78, 0.78, 0.07, yellow)
            letter(centerX: 0.385, centerY: 0.60, size: 0.30)
            block(0.28, 0.285, 0.72, 0.305, 0.01, dark)
            block(0.445, 0.325, 0.50, 0.385, 0.012, dark)
            block(0.52, 0.325, 0.575, 0.43, 0.012, dark)
            block(0.595, 0.325, 0.65, 0.53, 0.012, dark)
            block(0.67, 0.325, 0.725, 0.68, 0.012, red)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

/// El botón de Calendario, Prensa e Inversiones para tener esa parte como programa aparte.
struct SoloButton: View {
    let kind: Solo
    @ObservedObject private var apps = SoloApps.shared

    var body: some View {
        // Dentro de uno de esos programas no tiene sentido: ya es el programa aparte.
        if Solo.current == nil {
            Menu {
                if apps.installed.contains(kind) {
                    Button("Abrir «\(kind.title)» como programa aparte") { apps.open(kind) }
                    Button("Enseñarlo en el Finder") { apps.reveal(kind) }
                    Divider()
                    Button("Quitar el programa «\(kind.title)»") { apps.remove(kind) }
                } else {
                    Button("Crear el programa «\(kind.title)»") { Task { await apps.build(kind, open: true) } }
                    Text("Un icono propio que abre solo esta parte.")
                    Text("Es el mismo AlvidiNote: lo que cambies en uno se ve en el otro.")
                }
            } label: {
                if apps.busy == kind { ProgressView().controlSize(.small) } else { Image(systemName: "macwindow.badge.plus") }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Tener \(kind.title) como programa aparte, con su propio icono")
            .onAppear { apps.scan() }
            .alert("Programa aparte", isPresented: Binding(get: { apps.error != nil }, set: { if !$0 { apps.error = nil } })) {
                Button("Vale", role: .cancel) { apps.error = nil }
            } message: {
                Text(apps.error ?? "")
            }
        }
    }
}
