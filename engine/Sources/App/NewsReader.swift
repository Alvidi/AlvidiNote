import SwiftUI
import AppKit
import ImageIO

// MARK: Panel de lectura

/// Envuelve el contenido de la ventana: al pulsar una noticia aparece a la derecha un panel para leerla,
/// sin salir a internet. Si la ventana es estrecha, el panel la ocupa entera.
struct NewsReaderHost: ViewModifier {
    @EnvironmentObject var store: NewsStore
    @EnvironmentObject var model: AppModel
    @State private var wide = true
    /// El ancho del lector lo elige el usuario arrastrando la raya, igual que en el panel de las webs.
    @AppStorage("lectorAncho") private var stored = 460.0
    @State private var dragBase = 460.0
    @State private var total: CGFloat = 0

    /// Nunca deja a la izquierda menos de 380 puntos.
    private var width: CGFloat { min(max(360, CGFloat(stored)), max(320, total - 380)) }

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if let item = store.reading, wide {
                WebDivider(onStart: { dragBase = Double(width) },
                           onDrag: { dx in stored = Double(min(max(360, CGFloat(dragBase) - dx), max(320, total - 380))) })
                    .frame(width: 13)
                NewsReader(item: item).id(item.id).frame(width: width)
            }
        }
        .overlay {
            if let item = store.reading, !wide {
                NewsReader(item: item).id(item.id).background(.background)
            }
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { wide = geo.size.width >= 900; total = geo.size.width }
                .onChange(of: geo.size.width >= 900) { _, now in wide = now }
                // El ancho total solo se apunta con el lector abierto: cerrado, estirar la ventana no repinta nada de aquí.
                .onChange(of: geo.size.width) { _, now in if store.reading != nil { total = now } }
                .onChange(of: store.reading?.id) { _, _ in total = geo.size.width }
        })
        // Solo si hay algo abierto: poner «nada» encima de «nada» avisaba igual a todo lo que mira la Prensa, en cada cambio de página.
        .onChange(of: model.route) { _, _ in if store.reading != nil { store.reading = nil } }
    }
}

private struct NewsReader: View {
    let item: NewsItem
    @EnvironmentObject var store: NewsStore
    @State private var article: NewsArticle?
    @State private var loaded = false
    @EnvironmentObject var model: AppModel
    /// La página en la que se ha guardado esta noticia.
    @State private var savedAs: String?
    @State private var saving = false

    /// Guarda la noticia como una página del cuaderno: titular, texto, foto y el enlace al original.
    private func save(into parent: String?) {
        guard let store = model.store, !saving else { return }
        saving = true
        let photo = item.image ?? article?.image
        let blocks = article?.blocks ?? []
        Task { @MainActor in
            var lines: [String] = []
            if let photo, let (data, _) = try? await URLSession.shared.data(from: photo), NSImage(data: data) != nil,
               let name = try? store.saveAttachment(data: data, name: "noticia." + (photo.pathExtension.isEmpty ? "jpg" : photo.pathExtension)) {
                lines.append("![](\(name))")
            }
            lines.append("**\(item.source)** · [Ver la noticia original](\(item.id))")
            if !item.summary.isEmpty { lines.append("*" + item.summary.replacingOccurrences(of: "*", with: "") + "*") }
            for block in blocks { lines.append(block.heading ? "## " + block.text : block.text) }
            let page = try? store.create(title: item.title, parent: parent, icon: "📰", content: lines.joined(separator: "\n\n"))
            model.refresh()
            if let parent { model.setExpanded(parent, true) }
            savedAs = page?.meta.id
            saving = false
        }
    }

    private func openOutside() { if let link = item.link { NSWorkspace.shared.open(link) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(item.source).font(.callout.weight(.semibold)).foregroundStyle(Theme.green).lineLimit(1)
                NewsStamp(item: item, font: .callout)
                Spacer()
                if let savedAs {
                    Button("Guardada · Abrir") { model.route = .page(savedAs) }
                } else if saving {
                    ProgressView().controlSize(.small)
                } else {
                    Menu {
                        Button("Como página nueva") { save(into: nil) }
                        // Dentro de una de las páginas principales.
                        let roots = model.pages.filter { $0.parent == nil && !$0.isDatabase && !$0.isWhiteboard && !$0.archived && !model.isHidden($0.id) }.prefix(15)
                        if !roots.isEmpty {
                            Divider()
                            ForEach(Array(roots)) { p in Button("Dentro de «\(p.displayTitle)»") { save(into: p.id) } }
                        }
                    } label: { Label("Guardar", systemImage: "square.and.arrow.down") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Guardar la noticia como una página tuya (con su texto, su foto y el enlace al original)")
                }
                Button(action: openOutside) { Image(systemName: "safari") }.help("Abrir en el navegador")
                Button { store.reading = nil } label: { Image(systemName: "xmark") }
                    .help("Cerrar").keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let photo = item.image ?? article?.image {
                        NewsPhoto(url: photo, maxPixels: 1240)
                            .frame(maxWidth: .infinity).frame(height: 230)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Text(item.title).font(.system(size: 24, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    if !item.summary.isEmpty {
                        Text(item.summary).font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !loaded {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Cargando la noticia…").foregroundStyle(.secondary) }
                    } else if let blocks = article?.blocks, !blocks.isEmpty {
                        ForEach(blocks) { block in
                            if block.heading {
                                Text(block.text).font(.system(size: 17, weight: .semibold)).padding(.top, 6)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(block.text).font(.system(size: 15)).lineSpacing(5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Button("Ver la noticia completa en \(item.source)", action: openOutside)
                            .buttonStyle(.borderless).padding(.top, 4)
                    } else {
                        Text("No se ha podido sacar el texto de esta noticia.").foregroundStyle(.secondary)
                        Button("Abrir en el navegador", action: openOutside)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 40)
            }
        }
        .task {
            if let link = item.link { article = await NewsFeed.article(link) }
            loaded = true
        }
    }
}
