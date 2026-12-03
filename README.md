<p align="center">
  <img src="engine/Resources/Logo.png" width="128" alt="AlvidiNote">
</p>

<h1 align="center">AlvidiNote</h1>

<p align="center">
  Un cuaderno personal tipo Notion, <b>nativo para Mac</b> y <b>100 % local</b>.<br>
  Tus notas se quedan en tu ordenador. Siempre.
</p>

> ⚠️ **En desarrollo (WIP).** Funciona, pero todavía cambia a menudo y puede tener fallos. Haz copia de tu carpeta `data` de vez en cuando.

---

## Qué es

AlvidiNote es una app de notas para organizarlo todo: páginas dentro de páginas, bases de datos con campos, un archivo donde nada se pierde y un historial de versiones. Está hecha en Swift (SwiftUI + AppKit), sin servidores ni cuentas: lo que escribes se guarda como archivos de texto en una carpeta tuya.

### Funciones

- **Páginas dentro de páginas**, en una barra lateral con arrastrar y soltar.
- **Editor de texto**: escribe `/` al principio de una línea para insertar títulos, listas, tareas, citas, código, tablas o imágenes.
  - ⌘B y ⌘I ponen negrita y cursiva.
  - Las listas continúan solas al pulsar Intro, y las casillas `[ ]` se marcan con un clic.
  - Si pegas una imagen, se guarda y se ve dentro de la página.
- **Bases de datos** con vista de **tabla** y de **tablero**. Los campos pueden ser texto, número, selección, etiquetas, fecha, casilla o enlace. Cada fila es también una página.
- **Tablas y bases de datos dentro de las páginas** (`/tabla`, `/base de datos`).
- **Contabilidad**: una tabla de gastos con precio, periodo (mes, año…) y botón Activo / Inactivo. Abajo muestra el total al año y la media al mes, contando solo lo activo.
- **Asa ⋮⋮ en cada línea y bloque**, como en Notion: arrástrala para mover, o púlsala para eliminar, duplicar o convertir. ⌘⇧↑ / ⌘⇧↓ mueven la línea.
- **Navegación**: atrás y adelante (⌘[ ⌘]), y arrastrar páginas en la barra lateral para reordenarlas o meterlas dentro de otras.
- **Archivo**: al eliminar algo va al Archivo, desde donde se puede restaurar o borrar para siempre (con confirmación).
- **Historial** de cada página, para volver a cualquier versión anterior.
- **Búsqueda** en todo el cuaderno con ⌘K.
- **Inicio**: lo que tienes hoy, un mes en pequeño, tus enlaces, tus páginas como carpetas y lo último editado.
- **Pestañas y ruta**, como en Notion: varias pestañas abiertas (⌘T) y la ruta de la página arriba para saltar a cualquiera de sus páginas padre.
- **Subpáginas dentro de la página**: aparecen como una fila con su icono y su título (`/página` crea una).
- **Calendario propio**, con vista de mes (se desliza de forma continua) y de semana.
  - Etiquetas con color, eventos que se repiten (día, semana, mes, año) y avisos de macOS.
  - Al cambiar o borrar uno que se repite, pregunta si es solo ese o toda la serie; también se puede quitar un único día.
  - Botón derecho para copiar, pegar y eliminar.
  - Los eventos se guardan en `data/calendario.json`. No se conecta a Google ni al calendario de Apple.
- **Enlaces**: tus webs guardadas como si fueran apps, con su icono; se abren en tu navegador. Se guardan en `data/enlaces.json`. Para conseguir el icono, la app se lo pide a esa web: es la única vez que AlvidiNote sale a internet.
- **MCP**: un asistente de IA compatible (por ejemplo Claude, ChatGPT para Mac o Codex) puede buscar, leer y escribir en tu cuaderno, con respuestas cortas en Markdown. Se conecta con un botón desde **Opciones**.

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
│   ├── build.sh     compila la app
│   └── Compilar AlvidiNote.command   doble clic para compilar
└── referencias/     material de referencia para diseño (no forma parte de la app)
```

Todo va junto: el icono para abrir el programa, la carpeta `data` con lo que escribes y `engine` con el código.

## Tus datos

- Por defecto se guardan en **`data/`, al lado de `AlvidiNote.app`**. La primera vez la app te propone esa carpeta y puedes elegir otra. Luego se cambia en **Opciones** (en la barra lateral, o con ⌘,).
- **En el repositorio, `data/` va vacía.** Tu contenido nunca se sube: el `.gitignore` lo excluye, y la propia app crea dentro de `data/` otro `.gitignore` que la ignora entera.
- Cada página es un archivo Markdown en `data/paginas/` que se abre con cualquier editor. Las versiones anteriores van en `data/historial/` y las imágenes en `data/adjuntos/`.
- Si mueves la carpeta entera a otro sitio o a otro Mac, la app encuentra sus datos sola.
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

Está pensado para que a un agente le resulte fácil: una guía de cuatro líneas al conectarse, pocas herramientas, y donde se pide un id vale también el título exacto de la página. Los errores dicen cuál es el siguiente paso.

| Herramienta | Qué hace |
|---|---|
| `outline` | Árbol de páginas con sus ids |
| `search` | Busca en títulos, contenido y propiedades |
| `read_page` | Lee una página (o una base de datos como tabla) |
| `create_page` / `update_page` | Crea o edita páginas en Markdown |
| `move_page` / `archive_page` | Mueve o archiva (nunca borra) |
| `create_database` / `query_database` / `upsert_row` | Trabaja con bases de datos |

Lo que la IA lee viaja a ella como parte de la conversación. AlvidiNote no abre ningún puerto ni servidor en internet.

## Hoja de ruta

- [x] App nativa con páginas, editor, bases de datos, archivo e historial
- [x] Servidor MCP
- [x] Calendario propio con etiquetas, repeticiones y avisos
- [x] Enlaces, pestañas y pantalla de Inicio
- [ ] Pulido visual
- [ ] Importar desde Notion
- [ ] Más vistas de base de datos (lista)
- [ ] Leer desde el móvil
- [ ] Versiones firmadas para descargar

## Licencia

Todavía sin licencia definida (proyecto en desarrollo).

La carpeta `referencias/` contiene material de terceros con su propia licencia, incluida dentro de ella.
