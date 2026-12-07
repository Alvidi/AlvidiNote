import SwiftUI
import AppKit

/// Medidor para cazar tirones. Solo se activa si existe el archivo «.depurar» en la carpeta de datos.
/// Cada segundo en que pasa algo, apunta en el registro cuántas veces se ha repintado cada pantalla
/// y cuánto ha estado ocupado el hilo principal como máximo, y cuántas vueltas pasaron de 8,3 ms
/// (lo que dura un fotograma en una pantalla de 120 Hz; por encima se nota como tirón).
enum Perf {
    static let on: Bool = {
        guard let dir = AppSettings.dataDir else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(".depurar").path)
    }()

    private static var counts: [String: Int] = [:]
    private static var busyStart: CFAbsoluteTime = 0
    private static var worst: Double = 0
    private static var slow = 0
    private static var started = false

    /// Se llama desde el `body` de una vista para contar cuántas veces se recalcula.
    static func hit(_ name: String) {
        guard on else { return }
        counts[name, default: 0] += 1
    }

    private static var precise = 0
    private static var stepped = 0

    /// Qué manda el ratón al deslizar: gesto continuo (trackpad) o saltos de rueda.
    static func wheel(precise isPrecise: Bool) {
        guard on else { return }
        if isPrecise { precise += 1 } else { stepped += 1 }
        realScrolls += 1
        // Tras la prueba automática, se radiografía un rato de deslizamiento real.
        if testDone, realScrolls > 30 { sample(seconds: 4, name: "real") }
    }

    static func start() {
        guard on, !started else { return }
        started = true
        // Mide cuánto tarda cada vuelta del hilo principal, también mientras se desliza.
        // Dos observadores: uno arranca el reloj lo primero al despertar y otro lo para lo último antes de
        // dormir, después de que el sistema haya colocado y pintado las vistas (eso también cuenta como tirón).
        let begin = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.entry.rawValue, true, CFIndex.min) { _, _ in
            busyStart = CFAbsoluteTimeGetCurrent()
        }
        let end = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, CFIndex.max) { _, _ in
            guard busyStart > 0 else { return }
            let ms = (CFAbsoluteTimeGetCurrent() - busyStart) * 1000
            busyStart = 0
            if ms > worst { worst = ms }
            if ms > 8.3 { slow += 1 }
            // En la prueba solo cuentan las vueltas en las que la página se ha movido.
            if recording, stepped1 { samples.append(ms); stepped1 = false }
            if opening { openTotal += ms; if ms > openWorst { openWorst = ms }; if ms > 8.3 { openSlow += 1 } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), begin, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), end, .commonModes)
        // Solo mira qué tipo de gesto llega; no toca el evento.
        _ = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            wheel(precise: event.hasPreciseScrollingDeltas)
            return event
        }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            if precise + stepped > 0 {
                FileHandle.standardError.write(Data("MEDIDOR rueda: continuos=\(precise) saltos=\(stepped)\n".utf8))
                precise = 0
                stepped = 0
            }
            guard !openTesting else { return }
            guard !counts.isEmpty || slow > 0 else { worst = 0; return }
            let list = counts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            FileHandle.standardError.write(Data(String(format: "MEDIDOR peor=%.0fms lentas=%d | %@\n", worst, slow, list).utf8))
            counts = [:]
            worst = 0
            slow = 0
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: Radiografía: qué está haciendo la app por dentro

    private static var sampled: Set<String> = []
    private static var realScrolls = 0
    private static var testDone = false

    /// Lanza la herramienta «sample» de macOS sobre la propia app durante unos segundos y guarda el
    /// resultado junto al registro. Dice, función por función, en qué se va el tiempo.
    static func sample(seconds: Int, name: String) {
        guard on, !sampled.contains(name), let dir = AppSettings.dataDir else { return }
        sampled.insert(name)
        let out = dir.deletingLastPathComponent().appendingPathComponent("engine/build/muestra-\(name).txt")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        task.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "\(seconds)", "1", "-mayDie", "-file", out.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { FileHandle.standardError.write(Data("PRUEBA no puedo lanzar sample: \(error)\n".utf8)) }
    }

    // MARK: Prueba automática de deslizamiento

    private static var recording = false
    private static var samples: [Double] = []
    private static var stepped1 = false
    private static var toldHit = false
    private static var savedPointer: CGPoint?
    private static var mode = 0
    private static var band = 0
    private static var bandTotals: [Int: Double] = [:]
    private static var bandCounts: [Int: Int] = [:]
    private static var bandNames: [Int: String] = [:]
    private static var farthest: CGFloat = 0

    /// Si el archivo «.depurar» contiene la palabra «prueba», al arrancar la app desliza Inicio sola,
    /// arriba y abajo, con distintos bloques a la vista, y apunta cuánto cuesta cada fotograma.
    /// Así se puede medir sin que nadie tenga que mover el ratón.
    static func selfTestIfAsked() {
        guard on, let dir = AppSettings.dataDir,
              let text = try? String(contentsOf: dir.appendingPathComponent(".depurar"), encoding: .utf8),
              text.contains("prueba") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { runPhases() }
    }

    /// Manda a la app un evento de rueda «continuo» situado en el centro de la zona indicada.
    private static func sendScroll(pixels: Int32, over scroll: NSScrollView) {
        guard let window = scroll.window, let screen = NSScreen.screens.first,
              let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0) else { return }
        let inWindow = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        cg.location = CGPoint(x: onScreen.x, y: screen.frame.height - onScreen.y)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        guard let event = NSEvent(cgEvent: cg) else { return }
        // Se busca qué vista hay bajo ese punto (como hace el sistema) y se le entrega el evento.
        switch mode {
        case 1:
            // Directo a la zona de desplazamiento, saltándose la búsqueda de la vista bajo el puntero.
            scroll.scrollWheel(with: event)
        case 2:
            // Solo la búsqueda de la vista bajo el puntero, sin deslizar, barriendo la zona de arriba abajo.
            let y = scroll.bounds.minY + scroll.bounds.height * CGFloat(band) / 12 + 10
            let p = scroll.convert(NSPoint(x: scroll.bounds.midX, y: y), to: nil)
            let t0 = CFAbsoluteTimeGetCurrent()
            let found = (window.contentView?.superview ?? window.contentView)?.hitTest(p)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            bandTotals[band, default: 0] += ms
            bandCounts[band, default: 0] += 1
            bandNames[band] = found.map { String(describing: type(of: $0)) } ?? "nada"
            band = (band + 1) % 12
        case 3:
            // El camino nuevo: el repartidor de desplazamiento.
            MainActor.assumeIsolated { _ = ScrollRouter.shared.route(event, in: window, at: inWindow) }
        default:
            guard let hit = (window.contentView?.superview ?? window.contentView)?.hitTest(inWindow) else { return }
            if !toldHit { toldHit = true; FileHandle.standardError.write(Data("PRUEBA bajo el puntero: \(type(of: hit)) dentro de \(type(of: scroll))\n".utf8)) }
            hit.scrollWheel(with: event)
        }
    }

    private static func mainScroll() -> NSScrollView? {
        guard let root = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView else { return nil }
        var best: NSScrollView?
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.frame.width > (best?.frame.width ?? 300) { best = scroll }
            view.subviews.forEach(walk)
        }
        walk(root)
        return best
    }

    private static func runPhases() {
        let key = "inicioEncogidos"
        let original = UserDefaults.standard.string(forKey: key) ?? ""
        let blocks = ["notas", "hoy", "enlaces", "locales", "inversiones", "paginas", "recientes"]
        // Todo abierto, y luego quitando un bloque cada vez: lo que baje el tiempo es lo que cuesta ese bloque.
        _ = blocks
        let phases: [(String, String)] = [("camino normal", ""), ("camino nuevo", ""), ("solo buscar la vista", ""), ("camino nuevo otra vez", "")]
        func log(_ line: String) { FileHandle.standardError.write(Data(("PRUEBA " + line + "\n").utf8)) }

        func run(_ index: Int) {
            guard index < phases.count else {
                UserDefaults.standard.set(original, forKey: key)
                // Cuánto cuesta buscar la vista en cada franja de la pantalla, de arriba (0) abajo (11).
                let bands = (0..<12).map { i in String(format: "%d:%.1fms(%@)", i, (bandTotals[i] ?? 0) / Double(max(bandCounts[i] ?? 1, 1)), bandNames[i] ?? "-") }
                log("franjas " + bands.joined(separator: " "))
                log("fin")
                if let savedPointer { CGWarpMouseCursorPosition(savedPointer) }
                realScrolls = 0
                testDone = true
                return
            }
            let (name, collapsed) = phases[index]
            mode = [0, 3, 2, 3][min(index, 3)]
            if index == 3 { sample(seconds: 2, name: "camino-nuevo") }
            UserDefaults.standard.set(collapsed, forKey: key)
            // Se deja un momento para que la pantalla se recoloque antes de medir.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let scroll = mainScroll(), let doc = scroll.documentView else { log("\(name): no encuentro la zona de desplazamiento"); run(index + 1); return }
                let clip = scroll.contentView
                let top = clip.bounds.origin.y
                let travel = doc.frame.height - clip.bounds.height
                guard travel > 40 else { log("\(name): cabe entero, no hay recorrido"); run(index + 1); return }
                let steps = 180
                let perStep = max(2, Int(travel / CGFloat(steps)))
                var step = 0
                samples = []
                recording = true
                let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { timer in
                    step += 1
                    stepped1 = true
                    // Baja hasta el final y vuelve a subir, como un gesto continuo.
                    // Con eventos de desplazamiento de verdad (como los de un trackpad), para que pasen por el mismo
                    // camino que cuando deslizas tú: quién está bajo el puntero, gestos, zonas sensibles al ratón…
                    let down = step <= steps
                    sendScroll(pixels: down ? -Int32(perStep) : Int32(perStep), over: scroll)
                    farthest = max(farthest, abs(clip.bounds.origin.y - top))
                    if step == steps { log(String(format: "  a mitad: posicion=%.0f (arriba era %.0f)", clip.bounds.origin.y, top)) }
                    if step >= steps * 2 {
                        timer.invalidate()
                        recording = false
                        let sorted = samples.sorted()
                        let avg = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
                        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
                        let over = sorted.filter { $0 > 8.3 }.count
                        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
                        log(String(format: "%@: media=%.1fms mediana=%.1fms p95=%.1fms peor=%.1fms sobre8=%d de %d (recorrido %.0f)", name, avg, median, p95, sorted.last ?? 0, over, sorted.count, travel) + String(format: " movido=%.0f", farthest))
                        farthest = 0
                        run(index + 1)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        log("inicio")
        // El puntero se lleva encima de la zona que se desliza (como cuando lo haces tú) y luego se devuelve.
        // Con el puntero encima es cuando el sistema consulta qué hay debajo en cada fotograma.
        if let scroll = mainScroll(), let window = scroll.window, let screen = NSScreen.screens.first {
            let here = NSEvent.mouseLocation
            savedPointer = CGPoint(x: here.x, y: screen.frame.height - here.y)
            let center = window.convertPoint(toScreen: scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil))
            CGWarpMouseCursorPosition(CGPoint(x: center.x, y: screen.frame.height - center.y))
        }
        run(0)
    }

    // MARK: Prueba automática de apertura

    private static var opening = false
    private static var openTesting = false
    private static var openTotal = 0.0
    private static var openWorst = 0.0
    private static var openSlow = 0

    /// Si «.depurar» contiene «abrir» (y, detrás, los identificadores de las páginas que interesan), la app
    /// recorre sola las secciones y esas páginas y apunta cuánto ocupa el hilo principal abrir cada una.
    @MainActor static func openTestIfAsked(_ model: AppModel) {
        guard on, let dir = AppSettings.dataDir,
              let text = try? String(contentsOf: dir.appendingPathComponent(".depurar"), encoding: .utf8),
              let range = text.range(of: "abrir") else { return }
        let ids = text[range.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { runOpenTest(model, ids) } }
    }

    @MainActor private static func runOpenTest(_ model: AppModel, _ ids: [String]) {
        func log(_ line: String) { FileHandle.standardError.write(Data(("ABRIR " + line + "\n").utf8)) }
        var stops: [(String, Route)] = [("Inicio", .home), ("Calendario", .calendar), ("Enlaces web", .links), ("Enlaces locales", .localLinks),
                                        ("Notas", .notes), ("Prensa", .news), ("Inversiones", .invest), ("Archivo", .archive)]
        for id in ids where model.byId[id] != nil { stops.append(("pagina " + id.prefix(8), .page(id))) }
        // Dos vueltas: la primera vez que se abre algo y la segunda (ya con todo en memoria).
        let plan = stops + stops + [("Inicio", .home)]
        openTesting = true
        sample(seconds: Int(Double(plan.count) * 0.9) + 1, name: "abrir")
        log("inicio (\(plan.count) aperturas)")
        func step(_ index: Int) {
            guard index < plan.count else { openTesting = false; opening = false; log("fin"); return }
            let (name, route) = plan[index]
            counts = [:]
            openTotal = 0; openWorst = 0; openSlow = 0
            opening = true
            let t0 = CFAbsoluteTimeGetCurrent()
            model.route = route
            let setMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                MainActor.assumeIsolated {
                    opening = false
                    let list = counts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                    log(String(format: "%@ (vuelta %d): peor=%.0fms total=%.0fms lentas=%d ruta=%.1fms | %@", name, index < stops.count ? 1 : 2, openWorst, openTotal, openSlow, setMs, list))
                    step(index + 1)
                }
            }
        }
        step(0)
    }
}
