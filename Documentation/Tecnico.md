# AlvidiNote por dentro

Para quien quiere saber cómo está hecho, dónde se guarda cada cosa o compilarlo.

## Qué hay en la carpeta

```
AlvidiNote/
├── AlvidiNote.app     el programa (aparece al compilar)
├── Calendario.app     programas aparte, si los creas desde la app
├── Prensa.app
├── Inversiones.app
├── data/              TUS DATOS (en el repositorio va vacía)
├── Documentation/     esta documentación y la licencia
└── engine/            el código
    ├── Sources/
    │   ├── Core/      almacén en archivos, ajustes, importador, servidor MCP
    │   └── App/       interfaz SwiftUI y editor Markdown nativo
    ├── Resources/     icono, logo, Info.plist
    ├── Tools/         importador de Notion
    ├── Tests/         datos de ejemplo para las pruebas
    ├── build.sh       compila la app
    ├── Probar AlvidiNote.command     doble clic: compila y abre una copia de pruebas, sin tocar tu app
    └── Instalar lo probado.command   doble clic: pasa a tu app lo último probado, sin recompilar
```

### Probar sin tocar la app de verdad

`Probar AlvidiNote.command` compila, pasa las pruebas automáticas del editor de texto (`AlvidiNote pruebas`, resultado en `engine/build/pruebas-editor.txt`) y abre **AlvidiNote Pruebas**: el mismo programa con los datos de ejemplo de `engine/Tests/ejemplo`, copiados de nuevo cada vez a `engine/build/datos de prueba`. Esa copia no lee ni escribe tus datos ni tus ajustes, no hace copias de seguridad, no atiende a asistentes y no toca los programas aparte. Tu AlvidiNote sigue abierta mientras tanto.

Cuando lo probado está bien, `Instalar lo probado.command` lo pasa a tu app. Las mismas pruebas del editor se pasan en GitHub en cada subida.

### Instalar sin cerrar la app

`Instalar lo probado.command --dejar-abierta` hace lo mismo pero sin cerrar nada: pasa las pruebas, guarda la app de antes en `engine/build/apps anteriores` y cambia el programa por debajo. La app que tengas abierta sigue con la versión de antes y, a los pocos segundos, saca abajo una franja amarilla: **«Hay una versión nueva de AlvidiNote» · Reiniciar**. Reiniciar guarda lo pendiente (como ⌘Q) y la vuelve a abrir, ya nueva. Calendario, Prensa e Inversiones aparte se rehacen con la nueva en ese momento y, si están abiertos, sacan su propia franja.

Está escrito en Swift (SwiftUI y AppKit), sin dependencias externas. Necesita macOS 14 o posterior.

## Dónde se guarda cada cosa

Todo va en `data`, en archivos que se abren con cualquier editor:

| Qué | Dónde |
|---|---|
| Páginas y filas de bases de datos | `data/paginas/<id>.md`: unas líneas de datos y el texto en Markdown |
| Versiones anteriores | `data/historial/` |
| Imágenes y adjuntos | `data/adjuntos/` |
| Iconos de página | `data/iconos/` |
| Enlaces web y locales | `data/enlaces.json` |
| Periódicos y grupos | `data/prensa.json` |
| Notas rápidas y su archivo | `data/notas.json`, `data/notas-archivo.json` |
| Inversiones | `data/inversiones.json` |
| Cómo lo tienes organizado | `data/organizacion.json` |
| Diario de actividad | `data/.diario/` |

- Los eventos del calendario **no** se guardan aquí: viven en los calendarios de tu Mac.
- Las noticias tampoco: se bajan al abrir Prensa y se olvidan al cerrar.
- El `.gitignore` del proyecto excluye `data`, y la propia app crea otro dentro que la ignora entera.
- Si mueves la carpeta completa a otro sitio o a otro Mac, la app encuentra sus datos sola.

## Compilar

```sh
xcode-select --install     # solo la primera vez
cd engine && ./build.sh    # o doble clic en «Probar AlvidiNote.command» y luego «Instalar lo probado.command»
cd engine && ./build.sh && "./Instalar lo probado.command" --dejar-abierta   # compilar e instalar sin cerrar la app
```

- `./build.sh --instalar` la copia además a `/Applications`.
- `./build.sh --universal` la compila para Apple Silicon e Intel.
- `engine/Tools/Medir AlvidiNote.command` mide durante 25 segundos en qué se le va el tiempo a la app abierta (nombres de funciones, nunca datos) y lo deja en `engine/build/muestra.txt`. Además, cuando una página tarda más de 60 ms en verse, el diario de actividad apunta cuánto ha tardado.

La app se firma con un certificado propio que la compilación crea en tu llavero («AlvidiNote Local»). No es de Apple: sirve para que macOS la reconozca de una compilación a otra y no vuelva a pedir permisos.

GitHub compila la app con cada cambio (`.github/workflows/compilar.yml`), comprueba que el conector de asistentes responde y, con cada etiqueta `v*`, publica una versión.

## Programas aparte

Calendario, Prensa e Inversiones como programas propios no son otro código: la app hace una copia de sí misma, le cambia el nombre y el icono y la marca para que enseñe solo esa sección. Llevan la misma firma, así que macOS los trata como el mismo programa: comparten ajustes, permisos y la carpeta de datos. Cuando AlvidiNote cambia, las copias se rehacen solas al abrirlo.

## Importar de Notion

Exporta tu espacio de Notion en formato HTML, con subpáginas, descomprímelo y pásale la carpeta al importador:

```sh
python3 engine/Tools/importar_notion.py <carpeta exportada> <carpeta data>
```

Con `--probar` enseña lo que haría sin escribir nada. Con `--dentro=<id de página>` lo importado cuelga de esa página. Repetir la importación vuelve a escribir las mismas páginas, sin duplicarlas.

## Hoja de ruta

- [x] Páginas, editor, bases de datos, archivo e historial
- [x] Calendario conectado a las cuentas del Mac
- [x] Enlaces, pestañas y pantalla de Inicio
- [x] Prensa e Inversiones
- [x] Conector para asistentes de IA (MCP)
- [x] Importar desde Notion
- [x] Calendario, Prensa e Inversiones como programas aparte
- [ ] Verlo desde el iPhone
- [ ] Versiones firmadas para descargar
