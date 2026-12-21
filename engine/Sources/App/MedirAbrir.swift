import AppKit

/// Solo en una copia de pruebas abierta con «-medirAbrir YES» o «-medirDeslizar YES» (lo hacen «Medir abrir.command» y
/// «Medir guerras.command»): abre ella sola, varias veces, las páginas que dice «datos de prueba/.medir-paginas» (un id
/// por línea) y apunta en su diario cuánto tarda cada una en verse y en quedarse quieta. Con «-medirDeslizar» además la
/// recorre de arriba abajo y vuelta, como con el trackpad, y apunta cuánto dura cada fotograma. Al acabar se cierra.
/// No toca nada fuera de su carpeta de datos.
@MainActor
enum OpenBench {
    private static var activity: NSObjectProtocol?

    static func startIfAsked(_ model: AppModel) {
        let slide = UserDefaults.standard.bool(forKey: "medirDeslizar")
        guard TestMode.on, slide || UserDefaults.standard.bool(forKey: "medirAbrir") else { return }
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
            let rounds = slide ? 2 : 3
            Journal.log("Medir \(slide ? "deslizar" : "abrir"): empieza (\(found.count) de \(ids.count) páginas, \(rounds) vueltas; ventana \(seen ? "a la vista" : "tapada"))")
            for round in 1...rounds {
                Journal.log("Medir abrir: vuelta \(round)")
                for id in found {
                    Busy.start()
                    model.route = .page(id)
                    try? await Task.sleep(nanoseconds: slide ? 1_800_000_000 : 1_300_000_000)
                    Busy.report()
                    if round == 1 { census() }
                    if slide {
                        await Slide.run(down: true)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        await Slide.run(down: false)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                }
                model.route = .home
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            Journal.log("Medir abrir: termina")
            try? await Task.sleep(nanoseconds: 600_000_000)
            NSApp.terminate(nil)
        }
    }

    /// Cuántas vistas de AppKit tiene la ventana y de qué clase: cada control del sistema (menús, botones, campos) que
    /// SwiftUI mete en la página cuesta al abrirla y al deslizar, porque al entrar recalcula el orden del tabulador.
    static func census() {
        guard let window = NSApp.windows.filter({ $0.isVisible && $0.frame.width > 500 }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let root = window.contentView?.superview ?? window.contentView else { return }
        var kinds: [String: Int] = [:]
        var hosted: [String: Int] = [:]
        var total = 0
        func walk(_ v: NSView) {
            for sub in v.subviews {
                total += 1
                let full = String(describing: type(of: sub))
                var name = full
                if let cut = name.firstIndex(of: "<") { name = String(name[..<cut]) }
                kinds[name, default: 0] += 1
                // Qué control del sistema lleva dentro cada PlatformViewHost (lo que cuesta al aparecer).
                if name == "PlatformViewHost" {
                    let inner = sub.subviews.first.map { String(describing: type(of: $0)) } ?? "?"
                    hosted[String(full.dropFirst(17).prefix(70)) + " → " + inner, default: 0] += 1
                }
                walk(sub)
            }
        }
        walk(root)
        let top = kinds.sorted { $0.value > $1.value }.prefix(14).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        Journal.log("Medir: \(total) vistas de AppKit en la ventana: " + top)
        let inside = hosted.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key) ×\($0.value)" }.joined(separator: " | ")
        Journal.log("Medir: controles del sistema: " + inside)
    }
}

/// Solo al medir: la app cree que el puntero está quieto encima de la página mientras se desliza, como cuando se
/// desliza con el trackpad. Así lo que sale al pasar el ratón (botones de las filas y de los bloques) cuenta en la
/// medida, y no depende de dónde esté el ratón de verdad. El ratón de verdad no se mueve.
enum FakeMouse {
    static var point: NSPoint?
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let sel = #selector(getter: NSEvent.mouseLocation)
        guard let method = class_getClassMethod(NSEvent.self, sel) else { return }
        typealias Original = @convention(c) (AnyClass, Selector) -> NSPoint
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let fake: @convention(block) (AnyClass) -> NSPoint = { cls in FakeMouse.point ?? original(cls, sel) }
        method_setImplementation(method, imp_implementationWithBlock(fake))
    }
}

/// Cuánto trabaja el programa desde que se pide una página hasta que se queda quieto: lo que tarda de verdad en
/// verse entera, también lo que llega después del primer pintado (las bases de datos de dentro, por ejemplo).
@MainActor
enum Busy {
    private static var observer: CFRunLoopObserver?
    private static var begun: CFTimeInterval = 0
    private static var wake: CFTimeInterval = 0
    private static var lastEnd: CFTimeInterval = 0
    private static var work: CFTimeInterval = 0
    private static var longest: CFTimeInterval = 0
    private static var turns = 0

    static func start() {
        if observer == nil {
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
            let obs = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { _, activity in
                let now = CACurrentMediaTime()
                if activity == .afterWaiting { Busy.wake = now; return }
                let spent = now - Busy.wake
                // Menos de 4 ms es el ir y venir normal (el reloj, el ratón): no cuenta como trabajo de la página.
                guard spent > 0.004 else { return }
                Busy.work += spent
                Busy.turns += 1
                Busy.longest = max(Busy.longest, spent)
                Busy.lastEnd = now
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
            observer = obs
        }
        let now = CACurrentMediaTime()
        begun = now; wake = now; lastEnd = now
        work = 0; longest = 0; turns = 0
    }

    static func report() {
        Journal.log("Medir: quieta a los \(ms(lastEnd - begun)) ms (trabajo \(ms(work)) ms en \(turns) vueltas, la más larga \(ms(longest)) ms)")
    }

    static func ms(_ t: CFTimeInterval) -> Int { Int((t * 1000).rounded()) }
}

/// Recorre la página abierta con gestos de desplazamiento como los del trackpad (uno por fotograma, a 120 por segundo,
/// por el mismo camino que los de verdad) y apunta cuánto dura cada fotograma. Si un paso tarda más de 8 ms, el
/// siguiente llega tarde: la separación entre pasos es lo que se ve al deslizar.
@MainActor
final class Slide: NSObject {
    private let scroll: NSScrollView
    private let window: NSWindow
    private let down: Bool
    private var timer: Timer?
    private var done: CheckedContinuation<Void, Never>?
    private var last: CFTimeInterval = 0
    private var started: CFTimeInterval = 0
    private var gaps: [CFTimeInterval] = []
    private var eventTime: CFTimeInterval = 0
    private var steps = 0
    private var stuck = 0
    private var travelled: CGFloat = 0
    static let step: CGFloat = 30

    private init(_ scroll: NSScrollView, _ window: NSWindow, down: Bool) {
        self.scroll = scroll; self.window = window; self.down = down
    }

    static func run(down: Bool) async {
        guard let window = NSApp.windows.filter({ $0.isVisible && $0.frame.width > 500 }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let root = window.contentView?.superview ?? window.contentView,
              let scroll = biggest(in: root) else {
            Journal.log("Medir: deslizar, no encuentro la zona de la página")
            return
        }
        FakeMouse.install()
        // Un poco a la izquierda del centro: encima de las primeras columnas de las tablas y del texto.
        let spot = scroll.convert(NSPoint(x: scroll.bounds.minX + scroll.bounds.width * 0.3, y: scroll.bounds.midY), to: nil)
        FakeMouse.point = window.convertPoint(toScreen: spot)
        defer { FakeMouse.point = nil }
        let s = Slide(scroll, window, down: down)
        s.lastPosition = s.position
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            s.done = c
            s.started = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 120, target: s, selector: #selector(Slide.tick), userInfo: nil, repeats: true)
            RunLoop.main.add(t, forMode: .common)
            s.timer = t
        }
    }

    /// La zona desplazable en vertical más grande de la ventana: la de la página (la barra lateral es más estrecha).
    private static func biggest(in root: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestArea: CGFloat = 0
        func walk(_ v: NSView) {
            for sub in v.subviews where !sub.isHidden {
                if let sv = sub as? NSScrollView, !(sv is PassScrollView), let doc = sv.documentView,
                   doc.frame.height > sv.contentView.bounds.height + 1 {
                    let area = sv.frame.width * sv.frame.height
                    if area > bestArea { best = sv; bestArea = area }
                }
                walk(sub)
            }
        }
        walk(root)
        return best
    }

    /// Dónde está, contando desde arriba, y hasta dónde puede bajar.
    private var position: CGFloat {
        guard let doc = scroll.documentView else { return 0 }
        let b = scroll.contentView.bounds
        return doc.isFlipped ? b.minY : doc.frame.height - b.maxY
    }
    private var bottom: CGFloat {
        max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
    }

    /// Cómo se mueve la página: con gestos que entran por la cola de eventos como los del trackpad (lo normal), con
    /// gestos entregados a mano a la zona, o moviéndola directamente si ninguno de los dos la mueve.
    private enum Way: String { case queue = "gestos por la cola de eventos", router = "gestos entregados a mano", direct = "movida directamente" }
    private var way = Way.router
    private var lastPosition: CGFloat = 0

    private func send(_ phase: Int64) {
        let delta = Int32(down ? -Self.step : Self.step)
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        let center = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        if way == .queue {
            // Al punto de la pantalla donde está la página: el evento llega como uno de verdad (sin mover el puntero).
            let onScreen = window.convertPoint(toScreen: center)
            let height = NSScreen.screens.first?.frame.height ?? 0
            cg.location = CGPoint(x: onScreen.x, y: height - onScreen.y)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            cg.postToPid(getpid())
        } else {
            guard let event = NSEvent(cgEvent: cg) else { return }
            ScrollRouter.shared.route(event, in: window, at: center)
        }
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if last > 0 { gaps.append(now - last) }
        last = now
        let before = position
        let moved = abs(before - lastPosition)
        lastPosition = before
        if steps > 0 {
            travelled += moved
            if moved < 0.5 {
                stuck += 1
                // Los gestos llegan un instante después: si en 6 pasos no se ha movido, se prueba la manera siguiente.
                if stuck >= 6 {
                    stuck = 0
                    switch way {
                    case .queue: way = .router; gaps = []
                    case .router: way = .direct; gaps = []; Journal.log("Medir: los gestos no la mueven; se mueve directamente")
                    case .direct: finish(); return
                    }
                    steps = 0
                    started = CACurrentMediaTime(); eventTime = 0; travelled = 0; last = 0
                }
            } else {
                stuck = 0
            }
        }
        let atEnd = down ? before >= bottom - 0.5 : before <= 0.5
        if atEnd || steps >= 400 { finish(); return }
        let t0 = CACurrentMediaTime()
        if way == .direct {
            guard let doc = scroll.documentView else { finish(); return }
            let next = min(max(before + (down ? Self.step : -Self.step), 0), bottom)
            let b = scroll.contentView.bounds
            let y = doc.isFlipped ? next : doc.frame.height - b.height - next
            scroll.contentView.scroll(to: NSPoint(x: b.origin.x, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            send(steps == 0 ? 1 : 2)
        }
        nudgeHover()
        eventTime += CACurrentMediaTime() - t0
        steps += 1
    }

    /// Con el puntero quieto encima, macOS avisa a la página de que lo que hay debajo ha cambiado al moverse:
    /// aquí se hace lo mismo a mano en cada paso, en el punto de FakeMouse (el ratón de verdad no se toca).
    private var hoverHosts: [NSView] = []
    private func nudgeHover() {
        guard let p = FakeMouse.point, let content = window.contentView else { return }
        let inWindow = window.convertPoint(fromScreen: p)
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: inWindow, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        var now: [NSView] = []
        let a = CACurrentMediaTime()
        var v = content.hitTest(inWindow)
        while let x = v {
            if String(describing: type(of: x)).contains("HostingView") { now.append(x) }
            v = x.superview
        }
        let b = CACurrentMediaTime()
        for h in hoverHosts where !now.contains(where: { $0 === h }) { h.mouseMoved(with: event) }
        for h in now { h.mouseMoved(with: event) }
        hoverHosts = now
        hitTime += b - a
        moveTime += CACurrentMediaTime() - b
        hostNames = now.map { String(String(describing: type(of: $0)).prefix(20)) }.joined(separator: ">")
    }
    private var hitTime: CFTimeInterval = 0
    private var moveTime: CFTimeInterval = 0
    private var hostNames = ""

    private func finish() {
        timer?.invalidate()
        timer = nil
        if way != .direct && steps > 0 { send(4) }
        let total = CACurrentMediaTime() - started
        let sorted = gaps.sorted()
        let n = sorted.count
        if n > 0 {
            let mean = sorted.reduce(0, +) / Double(n)
            let median = sorted[n / 2]
            let p90 = sorted[min(n - 1, Int(Double(n) * 0.9))]
            let slow = sorted.filter { $0 > 0.0125 }.count
            let ideal = Double(n) / 120
            Journal.log("Medir: deslizar \(down ? "bajando" : "subiendo") \(Int(travelled)) pt en \(n) pasos: \(Busy.ms(total)) ms (ideal \(Busy.ms(ideal))); paso medio \(String(format: "%.1f", mean * 1000)) ms, mediana \(String(format: "%.1f", median * 1000)), 9 de cada 10 por debajo de \(String(format: "%.1f", p90 * 1000)), el peor \(Busy.ms(sorted.last ?? 0)); \(slow) pasos lentos (>12 ms); el gesto en sí \(String(format: "%.2f", eventTime * 1000 / Double(max(steps, 1)))) ms" + "; " + way.rawValue)
        } else {
            Journal.log("Medir: deslizar \(down ? "bajando" : "subiendo"): no se ha movido (alto \(Int(scroll.documentView?.frame.height ?? 0)), se ven \(Int(scroll.contentView.bounds.height)))")
        }
        if steps > 0 {
            Journal.log("Medir: por paso, buscar qué hay bajo el puntero \(String(format: "%.2f", hitTime * 1000 / Double(steps))) ms y avisar del puntero \(String(format: "%.2f", moveTime * 1000 / Double(steps))) ms (\(hostNames))")
        }
        done?.resume()
        done = nil
    }
}
