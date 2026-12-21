# Asistentes de IA

AlvidiNote puede dejar que un asistente (Claude, ChatGPT, Codex u otro compatible con MCP) lea y escriba en tu cuaderno. Es opcional: si no lo conectas, no pasa nada de esto.

## Conectar

En **Opciones → Agentes** se conecta sin escribir nada:

- **Claude** y **ChatGPT** (las apps del Mac): botón «Conectar».
- **Claude Code**: un comando listo para copiar.
- **Codex**: usa la misma conexión que ChatGPT (`~/.codex/config.toml`).

Hay un **modo de solo lectura**, para que el asistente pueda consultar pero no cambiar nada.

Después de actualizar AlvidiNote, cierra del todo el programa del asistente (⌘Q) y vuelve a abrirlo: hasta entonces no ve las herramientas nuevas.

Por dentro, el mismo programa hace de servidor MCP:

```sh
AlvidiNote.app/Contents/MacOS/AlvidiNote mcp
```

## Qué puede hacer

| Herramienta | Qué hace |
|---|---|
| `about` | Explica qué es cada sección y qué herramienta usar |
| `outline` | Árbol de páginas con sus ids |
| `search` | Busca en títulos, contenido y propiedades |
| `read_page` | Lee una página, o una base de datos como tabla. Las largas, por trozos. Al final dice qué páginas la enlazan («Enlazan aquí») |
| `create_page` / `update_page` | Crea o edita páginas en Markdown. `update_page` también cambia solo un trozo: un texto por otro (`find` + `replace`) o lo que hay bajo un título (`section`). El icono es un emoji o una imagen del Mac |
| `edit_table` | Cambia una celda, añade o quita una fila de una tabla escrita en el texto de una página. Las columnas se nombran sin su marca de color; un salto de línea dentro de una celda se escribe `<br>` |
| `page_history` / `restore_page` | Enseña las copias guardadas de una página y vuelve a una de ellas. Antes de cada cambio de un asistente se guarda copia |
| `move_page` / `archive_page` | Mueve o archiva (nunca borra) |
| `add_image` | Añade una imagen a una página (se copia a tus datos) |
| `project_access` | Apunta en una página un enlace suyo: una web, o una carpeta o programa del Mac |
| `create_database` / `query_database` / `upsert_row` | Crea bases de datos, las consulta y escribe filas |
| `set_options` | Pone las etiquetas de un campo, con su color |
| `set_property` | Añade, renombra o quita una columna |
| `calendar_list` / `calendar_events` / `calendar_save_event` / `calendar_delete_event` | Calendario: ver, crear, cambiar y eliminar eventos |
| `notes_list` / `notes_add` / `notes_update` / `notes_delete` | Notas rápidas |
| `links_list` / `links_add` / `links_remove` | Enlaces web y locales |
| `press_sources` / `press_news` / `press_add` / `press_remove` / `press_group` | Prensa: periódicos, titulares y grupos |
| `invest_list` / `invest_search` / `invest_add` / `invest_remove` | Inversiones: qué sigues y en qué carteras |

Donde se pide un id vale también el título exacto de la página.

Para enlazar otra página dentro del texto se escribe `[Título](id.md)`: es lo mismo que pone el menú «@» de la app.

## Lo que no puede hacer

- **Borrar.** Lo que quita va al Archivo, de donde se recupera.
- **Ver o cambiar cantidades de dinero** en Inversiones: ni participaciones, ni lo invertido, ni tus apuntes. Solo qué productos sigues.
- **Poner apodos a tus carpetas y archivos.** Un enlace a algo del Mac se ve siempre con su nombre real.
- **Tocar una página bloqueada.**

## Privacidad

- El asistente trabaja con los archivos de tu Mac. AlvidiNote no abre ningún puerto ni servidor en internet, y no existe ningún servidor de AlvidiNote.
- Lo que el asistente lee viaja a él como parte de la conversación: eso depende del asistente que uses, no de AlvidiNote.
- Todo lo que hace cada asistente queda apuntado en el diario (**Opciones → Mostrar el diario**).
- El calendario, las notas rápidas, los enlaces, la prensa y las inversiones los atiende la app abierta. Si está cerrada, se abre sola por detrás y se vuelve a cerrar al terminar.
