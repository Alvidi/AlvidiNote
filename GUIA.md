# Guía de AlvidiNote

Cómo funciona el programa, para quien lo abre por primera vez.

AlvidiNote es un cuaderno para el Mac. Todo lo que escribes se guarda en una carpeta de tu ordenador (`data`), en archivos de texto que puedes abrir con cualquier programa. No hay cuenta, ni nube, ni servidor.

## Lo primero

Al abrirlo por primera vez te pregunta dónde guardar tus datos. Después verás tres zonas:

- **Barra lateral** (izquierda): las secciones fijas arriba y tus páginas debajo.
- **Contenido** (centro): lo que tengas abierto.
- **Barra superior**: pestañas, deshacer y rehacer, historial y el menú «···» de la página.

Con **⌘K** buscas en todo: páginas, notas rápidas, enlaces, eventos del calendario y noticias.

## Páginas

Una página es un documento. Puede tener otras páginas dentro, sin límite.

- **Crear**: «Nueva página» en Inicio o en la barra lateral (⌘N).
- **Escribir**: como en cualquier editor. `#` y un espacio hace un título, `-` una lista, `>` una cita.
- **Icono**: pulsa el icono de la página para elegir un emoji o subir una imagen.
- **Ordenar**: arrastra las páginas en la barra lateral para cambiarlas de sitio o meterlas dentro de otra.
- **Color**: botón derecho sobre una página en la barra lateral → «Color». Sirve para distinguir proyectos de un vistazo.
- **Bloquear**: menú «···» → «Bloquear página», para leerla sin cambiarla por accidente.

### Meter cosas en una página: la barra «/»

Escribe **/** al principio de una línea y elige qué poner. Hay tres grupos:

1. **Texto**: títulos, listas, casillas para marcar, cita, código, separador, **cubo** e imagen.
2. **Piezas**: página, tabla, base de datos, tablero, cuentas, pizarra y «Editado hace poco».
3. **Enlaces**: una carpeta o archivo de tu Mac, un programa o una web. Se enlazan, no se copian.

También puedes **arrastrar una carpeta o un archivo desde el Finder** a la página: queda como enlace. Una imagen arrastrada se pone como imagen.

### Cubos

Un cubo es una caja con título donde agrupas bloques: páginas, enlaces, tableros, tablas…

- **Crear**: «/» → Cubo. O, desde el menú de cualquier bloque, «Meter en un cubo».
- **Título**: pulsa encima para cambiarlo.
- **Encoger**: la flecha de su izquierda.
- **Meter cosas**: su botón «Añadir», o arrastra un bloque encima (el cubo se ilumina en verde).
- **Ordenar dentro**: arrastra y suelta junto a otra cosa; una raya verde marca dónde quedará.
- **Sacar algo**: arrástralo fuera, o botón derecho → «Sacar del cubo».
- **Quitar el cubo**: la ✕ de su esquina. Lo de dentro se queda en la página.

### Mover y colocar

- Un **cubo** se coge de cualquier parte suya que no sea un botón. Un **enlace** o una **página**, de donde quieras.
- Los demás bloques tienen una **flechita verde** a su izquierda al pasar el ratón: arrástrala para moverlos, o púlsala para ver su menú.
- Suelta un bloque sobre el **lado** de otro y comparten fila (hasta tres). Suéltalo **encima o debajo** y cambia el orden.
- Mientras arrastras, una etiqueta sigue al puntero y una marca verde enseña dónde va a caer.

### Deshacer

Las flechas de la barra superior, o **⌘Z** y **⇧⌘Z**, deshacen y rehacen lo último de la página: texto, bloques movidos o quitados, cosas recién creadas. Además, cada página guarda un **historial** de versiones (el reloj de la barra superior).

### Nada se pierde

Lo que eliminas va al **Archivo** (abajo, en la barra lateral). Desde ahí se restaura o se borra para siempre. También van al Archivo las notas rápidas que tires.

Si dentro de una página hay algo que no está colocado en su texto (por ejemplo, algo creado por un agente), aparece al final en «Dentro, sin colocar en la página», con un botón para colocarlo y una papelera.

## Bases de datos, tableros y cuentas

- **Base de datos**: una tabla donde cada fila es también una página. Se ve como tabla o como tablero.
- **Tablero**: columnas (Por hacer, En curso, Hecho…) con tarjetas que arrastras.
- **Cuentas**: una tabla de gastos con su total.
- **Fechas al calendario**: si la base de datos tiene un campo de fecha, el botón «Conectar al calendario» hace que sus filas salgan en el Calendario, cada una en su día. No se escriben en el calendario de Apple.

## Las secciones fijas

- **Inicio**: un resumen de todo. Sus bloques se reordenan arrastrando, se encogen con su flecha y se quitan con la ✕.
- **Calendario**: usa los calendarios de tu Mac (los que tengas en la app Calendario, incluidos los de Google o iCloud). Con «Calendarios» eliges cuáles ver. Con dos dedos pasas de mes.
- **Enlaces web** y **Enlaces locales**: tus webs y tus carpetas más usadas, a un clic.
- **Notas rápidas**: papelitos de colores para apuntar algo al vuelo.
- **Prensa**: las últimas noticias de los periódicos que tú añadas. Se leen dentro de la app, sin anuncios, y con «Guardar» una noticia pasa a ser una página tuya.
- **Inversiones**: carteras y seguimiento, escritos a mano. No se conecta a ningún banco.

En Prensa, Inversiones e Inicio, **tira hacia abajo con dos dedos** estando arriba del todo para recargar.

## Tus datos

- Están en la carpeta `data`, junto al programa (o donde tú elijas en Opciones).
- Para llevarlos a otro Mac, copia esa carpeta. Va todo: páginas, enlaces, periódicos, notas y cómo lo tienes organizado.
- **Copia de seguridad** (Opciones): una al día, cada una en su archivo con fecha. Tú eliges la carpeta: local, un disco externo o una carpeta de iCloud Drive, Google Drive o Dropbox. AlvidiNote no se conecta a ninguna cuenta: solo deja el archivo en esa carpeta. Las copias se pueden cifrar con contraseña; si la pierdes, esas copias no se pueden abrir.
- **Diario** (Opciones → «Mostrar el diario»): un registro de lo que se hace en la app (qué se abre, se crea, se mueve y qué errores salen). No guarda lo que escribes. Sirve para entender qué pasó cuando algo falla.

## Agentes de IA

AlvidiNote puede dejar que un asistente (Claude u otro compatible con MCP) lea y escriba en tu cuaderno: crear páginas, apuntar eventos, añadir notas, enlaces o periódicos.

- Se configura en **Opciones → Agentes**. Hay un modo de solo lectura.
- El agente trabaja con los archivos de tu Mac. No se envía nada a ningún servidor de AlvidiNote, porque no existe.
- Los agentes nunca borran: lo que quitan va al Archivo.
- Lo que hace cada agente queda apuntado en el diario.

La lista de herramientas y los detalles técnicos están en el [README](README.md).
