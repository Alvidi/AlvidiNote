import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AlvidiNoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @StateObject private var calendar = CalendarStore()
    @StateObject private var links = LinkStore()
    @StateObject private var markets = MarketStore()

    var body: some Scene {
        Window("AlvidiNote", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(calendar)
                .environmentObject(links)
                .environmentObject(markets)
                .tint(Theme.green)
                .frame(minWidth: 860, minHeight: 540)
                .onChange(of: model.store?.root, initial: true) { _, root in calendar.load(root: root); links.load(root: root); markets.load(root: root) }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nueva página") { model.createPage() }
                    .keyboardShortcut("n")
                    .disabled(model.needsSetup)
                Button("Nueva base de datos") { model.createPage(database: true) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.needsSetup)
                Button("Nuevas cuentas") { model.createPage(budget: true) }
                    .disabled(model.needsSetup)
            }
            CommandGroup(after: .textEditing) {
                Button("Nueva pestaña") { model.newTab() }.keyboardShortcut("t")
                Button("Buscar en el cuaderno…") { model.showSearch = true }
                    .keyboardShortcut("k")
                    .disabled(model.needsSetup)
            }
            CommandGroup(before: .sidebar) {
                Button("Atrás") { model.goBack() }
                    .keyboardShortcut("[")
                    .disabled(!model.canGoBack)
                Button("Adelante") { model.goForward() }
                    .keyboardShortcut("]")
                    .disabled(!model.canGoForward)
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Abrir la carpeta de datos") {
                    if let r = model.store?.root { NSWorkspace.shared.activateFileViewerSelecting([r]) }
                }
            }
        }

        Settings {
            OptionsScreen()
                .environmentObject(model)
                .environmentObject(calendar)
                .environmentObject(links)
                .environmentObject(markets)
                .tint(Theme.green)
                .frame(width: 640, height: 620)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.needsSetup {
                WelcomeScreen()
            } else {
                NavigationSplitView {
                    Sidebar()
                        .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 360)
                } detail: {
                    VStack(spacing: 0) {
                        TabBar()
                        if case .page(let id)? = model.route, !model.path(of: id).isEmpty { Breadcrumb(id: id) }
                        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                        .animation(.easeOut(duration: 0.14), value: model.route)
                        .toolbar {
                            ToolbarItemGroup(placement: .navigation) {
                                Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                                    .disabled(!model.canGoBack)
                                    .help("Atrás (⌘[)")
                                Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                                    .disabled(!model.canGoForward)
                                    .help("Adelante (⌘])")
                            }
                        }
                }
                .sheet(isPresented: $model.showSearch) { SearchSheet().environmentObject(model) }
            }
        }
        .alert("Algo no ha ido bien", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Vale", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        ZStack {
                    switch model.route ?? .home {
                    case .home: HomeScreen()
                    case .archive: ArchiveScreen()
                    case .calendar: CalendarScreen()
                    case .links: LinksScreen(local: false)
                    case .localLinks: LinksScreen(local: true)
                    case .invest: InvestScreen()
                    case .settings: OptionsScreen()
                    case .page(let id): PageScreen(id: id, store: model.store).id(id).transition(.opacity)
                    }
        }
    }
}
