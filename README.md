<p align="center">
  <img src="engine/Resources/Logo.png" width="128" alt="AlvidiNote">
</p>

<h1 align="center">AlvidiNote</h1>

<p align="center">
  Un cuaderno personal tipo Notion, <b>nativo para Mac</b> y <b>100 % local</b>.<br>
  Tus notas se quedan en tu ordenador. Siempre.
</p>

> ⚠️ **En desarrollo.** Funciona y se usa a diario, pero todavía cambia a menudo y puede tener fallos.

## Qué es

AlvidiNote junta en una sola app de Mac lo que suele estar repartido en varias. Sin cuentas ni servidores: todo se guarda como archivos de texto en una carpeta tuya.

- **Páginas** dentro de páginas, con un editor tipo Notion: la barra «/», tablas, imágenes, código, desplegables, destacados y cubos para agrupar.
- **Bases de datos** en tabla o en tablero, donde cada fila es también una página.
- **Calendario** con las cuentas que ya tiene tu Mac (Google, iCloud, Outlook…).
- **Prensa**: las noticias de los periódicos que elijas, ordenados en grupos y sin anuncios.
- **Enlaces** a tus webs y a las carpetas y programas de tu Mac.
- **Inversiones**: precios y carteras, sin conectar ningún banco.
- **Notas rápidas**, pizarra para dibujar, búsqueda en todo con ⌘K.
- **Nada se pierde**: archivo, historial de versiones y copia de seguridad diaria.
- **Programas aparte**: Calendario, Prensa e Inversiones pueden tener su propio icono en el Dock.
- **Asistentes de IA**, si quieres: Claude, ChatGPT u otro compatible con MCP pueden leer y escribir en tu cuaderno.

## Instalar

Necesitas **macOS 14 (Sonoma) o posterior**.

1. Descarga este proyecto (botón verde **Code → Download ZIP**) y descomprímelo donde quieras.
2. Instala las herramientas de desarrollo de Apple, solo la primera vez. En la Terminal:
   ```sh
   xcode-select --install
   ```
3. Haz doble clic en `engine/Probar AlvidiNote.command`. Compila y abre una copia de pruebas con datos de ejemplo (lleva una franja naranja arriba).
4. Haz doble clic en `engine/Instalar lo probado.command`. Aparece `AlvidiNote.app` en la carpeta principal y se abre.

La primera vez, la compilación crea en tu llavero un certificado propio («AlvidiNote Local») y macOS pide la contraseña para usarlo: elige **Permitir siempre**. Así macOS reconoce la app de una compilación a otra y no vuelve a pedir los permisos cada vez.

## Tus datos

Se guardan en la carpeta `data`, junto al programa, o donde tú elijas. En este repositorio `data` va vacía: lo que escribes nunca se sube. Cada página es un archivo Markdown que se abre con cualquier editor.

## Documentación

- **[Guía de uso](Documentation/Guia.md)**: cómo funciona todo, sección por sección.
- **[Asistentes de IA](Documentation/Asistentes.md)**: cómo conectar uno y qué puede hacer.
- **[Por dentro](Documentation/Tecnico.md)**: cómo está hecho, dónde se guarda cada cosa y cómo se compila.

## Uso y licencia

AlvidiNote es **gratis**: cualquiera puede descargarla y usarla. No se puede **vender**, **redistribuir** ni **publicar versiones modificadas** sin permiso de su autor. El código está a la vista para que se vea cómo funciona y para compilarla uno mismo, no para reutilizarlo en otros productos.

Las condiciones completas están en [`Documentation/LICENSE`](Documentation/LICENSE) y dentro de la app, en **Opciones → Uso y licencia**.
