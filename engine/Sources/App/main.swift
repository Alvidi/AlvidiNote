import SwiftUI

// «AlvidiNote mcp» arranca el servidor MCP para asistentes de IA. Sin argumentos, abre la app.
if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPServer.run()
}

// «AlvidiNote pruebas» pasa las pruebas sin abrir ninguna ventana y sale con 0 si todas van bien: las del editor de texto
// (SelfTest) y las de los datos y el conector (DataTests). Antes de nada se aíslan: nunca tocan tus datos ni tus ajustes.
if CommandLine.arguments.dropFirst().first == "pruebas" {
    DataTests.isolate()
    SelfTest.run()
}

// En la carpeta de desarrollo (hay un «engine/build» junto a la app) los avisos internos se guardan
// en engine/build/app.log para poder depurar. En una instalación normal no se escribe nada.
do {
    let build = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("engine/build", isDirectory: true)
    var isDir: ObjCBool = false
    if Solo.current == nil, FileManager.default.fileExists(atPath: build.path, isDirectory: &isDir), isDir.boolValue {
        _ = freopen(build.appendingPathComponent("app.log").path, "w", stderr)
        setvbuf(stderr, nil, _IOLBF, 0)
    }
}

// La organización guardada con los datos se aplica antes de que arranque nada: así todo nace ya en su sitio.
if let dir = AppSettings.dataDir { PrefsMirror.attach(dir) }

AlvidiNoteApp.main()
