import Foundation

/// La copia de pruebas («AlvidiNote Pruebas»): el mismo programa, pero con datos de ejemplo propios y sin nada que
/// salga de ahí. Sirve para comprobar los cambios en pantalla sin tocar la app ni los datos de verdad.
/// La marca la pone «Probar AlvidiNote.command» en el Info.plist de esa copia.
enum TestMode {
    static let on = (Bundle.main.object(forInfoDictionaryKey: "AlvidiNotePruebas") as? Bool) == true

    /// Los datos de ejemplo viven junto a la copia de pruebas (engine/build/datos de prueba) y se rehacen en cada prueba.
    static var dataDir: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("datos de prueba", isDirectory: true)
    }
}
