import SwiftUI

// «AlvidiNote mcp» arranca el servidor MCP para asistentes de IA. Sin argumentos, abre la app.
if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPServer.run()
}
AlvidiNoteApp.main()
