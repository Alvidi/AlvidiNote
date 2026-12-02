import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AlvidiNoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("AlvidiNote", id: "main") {
            RootView()
                .environmentObject(model)
                .tint(Theme.green)
                .frame(minWidth: 860, minHeight: 540)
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
            }
            CommandGroup(after: .textEditing) {
                Button("Buscar en el cuaderno…") { model.showSearch = true }
                    .keyboardShortcut("k")
                    .disabled(model.needsSetup)
            }
            CommandGroup(replacing: .help) {
                Button("Abrir la carpeta de datos") {
                    if let r = model.store?.root { NSWorkspace.shared.activateFileViewerSelecting([r]) }
                }
            }
        }

        Settings {
            SettingsScreen()
                .environmentObject(model)
                .tint(Theme.green)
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
                    switch model.route ?? .home {
                    case .home: HomeScreen()
                    case .archive: ArchiveScreen()
                    case .page(let id): PageScreen(id: id).id(id)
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
}
