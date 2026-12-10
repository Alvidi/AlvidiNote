<p align="center">
  <img src="../engine/Resources/Logo.png" width="128" alt="AlvidiNote">
</p>

<h1 align="center">AlvidiNote</h1>

<p align="center">
  Un cuaderno personal tipo Notion, <b>nativo para Mac</b> y <b>100 % local</b>.<br>
  Tus notas se quedan en tu ordenador. Siempre.
</p>

> ⚠️ **En desarrollo (WIP).** Funciona, pero todavía cambia a menudo y puede tener fallos. Haz copia de tu carpeta `data` de vez en cuando.

---

**¿Primera vez?** Lee la [guía de uso](GUIA.md): cómo funcionan las páginas, la barra «/», los cubos, las copias de seguridad y los agentes.

## Qué es

AlvidiNote junta en una sola app de Mac lo que suele estar repartido en varias: notas, bases de datos, calendario, enlaces e inversiones. Sin cuentas ni servidores: todo se guarda como archivos de texto en una carpeta tuya.

- **Notas**: páginas dentro de páginas, con un editor tipo Notion (títulos, listas, tareas, tablas, imágenes y código con colores según el lenguaje).
- **Bases de datos**: en tabla (agrupada y filtrada si quieres) o en tablero; cada fila es también una página. Un campo de fecha se puede conectar al calendario.
- **Todo se mete en la página con «/»**: tablas, bases de datos, tableros, cuentas, pizarras, enlaces a webs o a carpetas y programas del Mac (enlazados, no copiados) y un resumen de lo editado hace poco.
- **Desplegables y destacados**: secciones que se recogen y recuadros de aviso con icono y color.
- **Mover sin lío**: arrastra un bloque a otra página de la barra lateral, o usa «Mover a…» y «Duplicar».
- **Cubos**: cajas con título donde agrupas bloques. Se arrastran, se ponen uno al lado de otro y se encogen. Con ellos una página hace de centro de un proyecto.
- **Tareas**: un tablero tipo Trello, con sus columnas Por hacer, En curso y Hecho.
- **Pizarra**: una página para dibujar a mano.
- **Notas rápidas**: pósits para apuntar algo y tirarlo después.
- **Prensa**: las últimas noticias de los periódicos que elijas, en orden de salida. Los ordenas en grupos (Videojuegos, Deporte…) para leer por tema. Se leen dentro de la app, sin anuncios, y se guardan como página o como enlace.
- **Calendario**: usa las cuentas que ya tiene tu Mac (Google, iCloud, Outlook…). Los eventos de varios días son una sola barra, o se parten en días sueltos. Se señalan con un clic (varios con Mayúsculas) para copiarlos, pegarlos o moverlos juntos.
- **Enlaces web**: tus webs guardadas como si fueran apps.
- **Enlaces locales**: las carpetas de tus proyectos, a un clic del Finder. Se añaden arrastrándolas desde el Finder.
- **Menús a mano**: lo que sale con el botón derecho sale también con los tres puntos «···» al pasar el ratón.
- **Inversiones**: precios, carteras y una versión sencilla (apuntas lo que metes y lo que vale), sin conectar ningún banco.
- **Nada se pierde**: archivo (también para las notas rápidas), historial de versiones y copia de seguridad diaria en la carpeta que elijas.
- **Búsqueda con ⌘K** en todo: páginas, notas rápidas, enlaces, eventos y noticias.
- **Tu carpeta, tu app**: en `data` va también cómo lo tienes organizado. Te la llevas a otro Mac y aparece todo igual.
- **Importa de Notion** y, si quieres, **se conecta con una IA** (MCP).

## Estructura del proyecto

```
AlvidiNote/
├── AlvidiNote.app   ← el programa (aparece al compilar o al descargar)
├── data/            ← TUS DATOS (en el repositorio va vacía)
├── engine/          ← el código del programa
│   ├── Sources/
│   │   ├── Core/    almacén en archivos, ajustes, importador, servidor MCP
│   │   └── App/     interfaz SwiftUI y editor Markdown nativo
│   ├── Resources/   icono, logo, Info.plist
│   ├── Tools/       importador de Notion
│   ├── build.sh     compila la app
│   └── Compilar AlvidiNote.command   doble clic para compilar
```

Todo va junto: el icono para abrir el programa, la carpeta `data` con lo que escribes y `engine` con el código.

## Tus datos

- Por defecto se guardan en **`data/`, al lado de `AlvidiNote.app`**. La primera vez la app te propone esa carpeta y puedes elegir otra. Luego se cambia en **Opciones** (en la barra lateral, o con ⌘,).
- **En el repositorio, `data/` va vacía.** Tu contenido nunca se sube: el `.gitignore` lo excluye, y la propia app crea dentro de `data/` otro `.gitignore` que la ignora entera.
- Cada página es un archivo Markdown en `data/paginas/` que se abre con cualquier editor. Las versiones anteriores van en `data/historial/` y las imágenes en `data/adjuntos/`.
- Si mueves la carpeta entera a otro sitio o a otro Mac, la app encuentra sus datos sola.
- **Copia de seguridad**: una al día, cada una en su archivo con fecha, en la carpeta que elijas en Opciones (por defecto, `copias de seguridad/` junto a `data/`). Puede ser una carpeta de iCloud Drive, Google Drive o Dropbox: la app no se conecta a ninguna cuenta, solo escribe el archivo. Se pueden cifrar con contraseña.
- Para actualizar el programa, cambia solo `AlvidiNote.app`; `data/` no se toca. Si tiras solo el icono, tus datos se quedan.

## Instalar

Necesitas **macOS 14 (Sonoma) o posterior**.

### Opción A: compilarla tú

1. Instala las herramientas de desarrollo de Apple (solo la primera vez):
   ```sh
   xcode-select --install
   ```
2. Haz doble clic en `engine/Compilar AlvidiNote.command`, o desde la Terminal:
   ```sh
   cd engine && ./build.sh
   ```
3. Aparece `AlvidiNote.app` en la carpeta principal. Ábrela.

La primera vez, la compilación crea en tu llavero un certificado propio («AlvidiNote Local») y macOS te pide la contraseña para usarlo: elige **Permitir siempre**. Sirve para que macOS reconozca la app de una compilación a otra y no vuelva a pedirte los permisos (calendario, carpetas) cada vez.

### Opción B: descargarla ya compilada

Cuando haya versiones publicadas, estarán en **[Releases](../../releases)**:

1. Descarga `AlvidiNote.zip`, descomprímelo y pon la carpeta donde quieras.
2. La primera vez, macOS avisará de que no puede comprobar la app, porque no está firmada por Apple. Ábrela una vez y luego ve a *Ajustes del Sistema → Privacidad y seguridad* → **Abrir igualmente**.

GitHub compila la app automáticamente (`.github/workflows/compilar.yml`): con cada cambio comprueba que compila, y con cada etiqueta `v*` publica una versión.

## Conectar una IA (MCP)

El mismo programa hace de servidor MCP:

```sh
AlvidiNote.app/Contents/MacOS/AlvidiNote mcp
```

En **Opciones** se conecta sin escribir nada:

- **Claude** y **ChatGPT** (las apps del Mac): botón «Conectar».
- **Claude Code**: un comando listo para copiar.
- **Codex**: usa la misma conexión que ChatGPT (`~/.codex/config.toml`).

Está pensado para que a un agente le resulte fácil, también a los modelos pequeños: una guía corta al conectarse que dice qué herramienta va con cada cosa, la fecha de hoy, y errores que explican el siguiente paso. Donde se pide un id vale también el título exacto de la página. El agente no necesita tocar la pantalla.

| Herramienta | Qué hace |
|---|---|
| `outline` | Árbol de páginas con sus ids |
| `search` | Busca en títulos, contenido y propiedades |
| `read_page` | Lee una página (o una base de datos como tabla) |
| `create_page` / `update_page` | Crea o edita páginas en Markdown. El icono es un emoji o una imagen del Mac |
| `move_page` / `archive_page` | Mueve o archiva (nunca borra) |
| `project_access` | Apunta en una página un enlace suyo (una web, o una carpeta o programa del Mac) |
| `create_database` / `query_database` / `upsert_row` | Trabaja con bases de datos |
| `set_options` | Pone las etiquetas de un campo de una base de datos, con su color |
| `set_property` | Añade, renombra o quita una columna de una base de datos que ya existe |
| `press_group` | Ordena los periódicos de Prensa en grupos |
| `add_image` | Añade una imagen a una página (se copia a tus datos) |
| `calendar_list` / `calendar_events` / `calendar_save_event` / `calendar_delete_event` | Calendario: ver, crear, cambiar y eliminar eventos |
| `notes_list` / `notes_add` / `notes_update` / `notes_delete` | Notas rápidas |
| `links_list` / `links_add` / `links_remove` | Enlaces web y locales |
| `press_sources` / `press_news` / `press_add` / `press_remove` | Prensa: periódicos y titulares |
| `invest_list` / `invest_search` / `invest_add` / `invest_remove` | Inversiones: qué sigues y en qué carteras (nunca cantidades de dinero) |
| `about` | Qué es cada sección y qué herramienta usar |

El calendario, las notas rápidas, los enlaces y la prensa los atiende la app abierta; si está cerrada, se abre sola por detrás y se vuelve a cerrar al terminar.

Lo que la IA lee viaja a ella como parte de la conversación. AlvidiNote no abre ningún puerto ni servidor en internet.

## Hoja de ruta

- [x] App nativa con páginas, editor, bases de datos, archivo e historial
- [x] Servidor MCP
- [x] Calendario conectado a las cuentas del Mac
- [x] Enlaces, pestañas y pantalla de Inicio
- [ ] Pulido visual
- [x] Importar desde Notion
- [x] Inversiones: seguimiento y carteras
- [ ] Más vistas de base de datos (lista)
- [ ] Leer desde el móvil
- [ ] Versiones firmadas para descargar

## Uso y licencia

AlvidiNote es **gratis**: cualquiera puede descargarla y usarla.

No se puede **vender**, **redistribuir** ni **publicar versiones modificadas** sin permiso de su autor. El código está a la vista para que se vea cómo funciona y para compilarla uno mismo, no para reutilizarlo en otros productos.

Las condiciones completas están en [`LICENSE`](LICENSE) y dentro de la app, en **Opciones → Uso y licencia**.
