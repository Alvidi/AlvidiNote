import SwiftUI

// «AlvidiNote mcp» arranca el servidor MCP para asistentes de IA. Sin argumentos, abre la app.
if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPServer.run()
}

// En la carpeta de desarrollo (hay un «engine/build» junto a la app) los avisos internos se guardan
// en engine/build/app.log para poder depurar. En una instalación normal no se escribe nada.
do {
    let build = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("engine/build", isDirectory: true)
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: build.path, isDirectory: &isDir), isDir.boolValue {
        _ = freopen(build.appendingPathComponent("app.log").path, "w", stderr)
        setvbuf(stderr, nil, _IOLBF, 0)
    }
}

AlvidiNoteApp.main()
