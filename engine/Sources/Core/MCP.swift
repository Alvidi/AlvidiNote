// Servidor MCP de AlvidiNote (stdio). Se arranca con: AlvidiNote mcp
// Herramientas compactas: respuestas cortas en Markdown para que una IA gaste pocos tokens.
import Foundation

enum MCPServer {
    static let version = "0.15.0"

    /// Lo primero que lee un agente al conectarse: corto y directo.
    static let guide = """
    AlvidiNote es la app personal del usuario (como Notion), en su Mac. Tiene varias secciones; usa la herramienta de la sección que toque:
    - CALENDARIO («apúntame», cita, viaje, cumpleaños, recordatorio con fecha): `calendar_save_event`. Para ver qué hay: `calendar_events`. No crees páginas ni bases de datos para esto. Los calendarios hacen de etiquetas: elige por su nombre el que encaje con el tema (un viaje, en el de vacaciones; algo personal, en el de diario) y no lo dejes en el de por defecto si otro encaja mejor. `calendar_list` te los enseña.
    - NOTAS RÁPIDAS (sticky notes, pósits, «apunta esto»): `notes_add`. Para verlas: `notes_list`. Para cambiar una: `notes_update`.
    - ENLACES (webs guardadas y carpetas del Mac): `links_list`, `links_add`, `links_remove`.
    - PRENSA (los periódicos que lee el usuario): `press_sources` para ver cuáles tiene, `press_add` y `press_remove` para ponerle o quitarle uno, `press_group` para ordenarlos en grupos (Videojuegos, Humor…; el usuario lee por grupo), `press_news` para leer los titulares.
    - INVERSIONES (las empresas, fondos y criptomonedas que sigue el usuario): `invest_list` para ver qué tiene en Seguimiento y en sus carteras, `invest_search` para encontrar el símbolo de un producto, `invest_add` para apuntarlo (en Seguimiento, o en una cartera con `portfolio`) y `invest_remove` para quitarlo. Solo se apunta QUÉ sigue: las cantidades de dinero y de participaciones las pone él en la app y no se pueden ver ni cambiar desde aquí. No des consejos de inversión.
    - IMÁGENES en una página: `add_image` (la copia a los datos del usuario; no pegues direcciones de internet en el texto, que caducan).
    - PÁGINAS (el cuaderno: documentos en Markdown y bases de datos): `outline` para ver qué hay, `search` para encontrar algo, `read_page` para leer, `create_page` y `update_page` para escribir, `upsert_row` para filas de bases de datos. Para corregir algo en una página que ya existe NO la reenvíes entera: `update_page` con `find` + `replace` cambia solo ese texto, con `section` cambia lo que hay bajo un título, y `edit_table` cambia una celda o una fila de una tabla del texto. Reemplazar la página entera (mode=replace) con lo que devuelve `read_page` estropea las bases de datos y subpáginas insertadas, que ahí salen descritas con palabras. Cada cambio guarda antes una copia: `page_history` y `restore_page` permiten volver atrás.
    - PROYECTOS: no hay un tipo «proyecto»; un proyecto es una página normal que lo tiene todo dentro. Cada página puede llevar sus propios enlaces (webs, carpetas y programas del Mac), que son bloques dentro de ella: al leerla con `read_page` salen como «ENLACES», y se apuntan con `project_access` (por ejemplo su GitHub). Úsalos para saber dónde está cada cosa. Lo que es del proyecto va dentro de su página: `move_page` para meter páginas y `create_page` con `parent` para crear nuevas.
    - ICONOS: un emoji en `icon`, o una imagen del Mac con `icon_image` (ruta completa). Si el original lleva un icono que no es emoji ni imagen (los propios de Notion), pon el emoji que más se parezca.
    - TABLAS en el texto: son tablas Markdown. Para dar color de fondo a una celda, empiézala por el color entre llaves: `{blue} texto` (gray, brown, orange, yellow, green, blue, purple, pink, red). Para un salto de línea dentro de una celda, escribe `<br>`.
    - DESPLEGABLES (un título que esconde su texto; los «toggle» de Notion): una línea `<!-- desplegable: Título -->`, debajo el texto en Markdown y, para cerrar, `<!-- /desplegable -->`. DESTACADOS (los «callout»): `<!-- destacado: 💡 | blue -->`, el texto, y `<!-- /destacado -->` (icono y color: gray, brown, orange, yellow, green, blue, purple, pink, red).
    - ENLACES A OTRAS PÁGINAS dentro del texto (las menciones «@» de Notion): `[Título](ID.md)`, con el título y el id de la página (el id es el nombre de su archivo). Es lo que pone el usuario al escribir @ en una página. Para enlazar una página desde el texto, escríbelo así. `read_page` dice al final qué páginas enlazan a la que lees («Enlazan aquí»).
    - ETIQUETAS de una base de datos (select): su color se da al crearla, con {name, color}, o después con `set_options`.
    - MAQUETAR una página (lo que el usuario hace con «/»). Cada bloque es una línea propia, con una línea en blanco antes y después:
      · Cubo (una caja con título que agrupa bloques): `<!-- cubo: Título -->`, dentro las líneas de sus bloques y, para cerrar, `<!-- /cubo -->`. Dentro solo van bloques (subpáginas, bases de datos, enlaces), no texto.
      · Fila (hasta tres bloques uno al lado de otro): `<!-- fila -->`, los bloques, `<!-- /fila -->`.
      · Enlace a una web o a una carpeta, archivo o programa del Mac: `<!-- enlace: Nombre | https://… -->` o `<!-- enlace: Nombre | /ruta/en/el/Mac -->` (más cómodo con `project_access`). A las carpetas, archivos y programas del Mac NO se les pone nombre: se ven siempre con su nombre real, y el que escribas se ignora.
      · «Editado hace poco» (lo pendiente y lo último tocado dentro de la página): `<!-- widget:recientes -->`.
      · Una subpágina o una base de datos ya creadas: `<!-- pagina:ID -->` y `<!-- base:ID -->` (con color de fondo: `<!-- pagina:ID blue -->`).
    - Si `about` nombra una herramienta que no te aparece, es que tu programa arrancó antes de que AlvidiNote se actualizara: dile al usuario que lo cierre del todo en el Mac (⌘Q) y lo vuelva a abrir. No intentes suplirla de otra forma.
    - En el texto de una página puede haber líneas como `<!-- widget:… -->`, `<!-- enlace: … -->`, `<!-- fila -->`, `<!-- cubo: Título -->` o `<!-- base:… -->`: son bloques que el usuario ha colocado. No las borres ni las cambies al editar.
    Fechas: «2027-03-20» para un día entero, «2027-03-20T19:00» para una hora (hora local del Mac). Donde se pide el id de una página vale su título exacto. Las respuestas son cortas a propósito; pide más con `limit` solo si hace falta. No hace falta tocar la pantalla del usuario para nada de esto. Todo se guarda solo en el Mac del usuario: no apuntes sus cosas en ningún otro sitio. Si una herramienta dice que la app no responde, díselo al usuario tal cual.
    """

    static func run() -> Never {
        guard let dir = AppSettings.dataDir else {
            FileHandle.standardError.write(Data("AlvidiNote todavía no tiene carpeta de datos. Abre la app una vez y elige dónde guardarlos.\n".utf8))
            exit(1)
        }
        let store: Store
        do { store = try Store(root: dir) } catch {
            FileHandle.standardError.write(Data("No se puede abrir \(dir.path): \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        let tools = Tools(store: store)
        Journal.attach(dir)
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            guard let id, !(id is NSNull) else { continue } // notificaciones: no se responden
            switch method {
            case "initialize":
                send(id: id, result: [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "alvidinote", "version": version],
                    "instructions": MCPServer.guide + "\n" + AgentDate.today(),
                ])
            case "ping":
                send(id: id, result: [:])
            case "tools/list":
                let all = Tools.definitions
                send(id: id, result: ["tools": AppSettings.mcpReadOnly ? all.filter { Tools.readOnlyNames.contains($0["name"] as? String ?? "") } : all])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                Journal.log("\(name) " + Journal.brief(args), who: "agente")
                do {
                    let text = try tools.call(name, args)
                    Journal.log("   → bien: " + String(text.prefix(140)), who: "agente")
                    send(id: id, result: ["content": [["type": "text", "text": text]]])
                } catch {
                    Journal.log("   → ERROR: " + error.localizedDescription, who: "agente")
                    send(id: id, result: ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
                }
            default:
                send(id: id, error: ["code": -32601, "message": "Método desconocido: \(method)"])
            }
        }
        exit(0)
    }

    private static func send(id: Any, result: [String: Any]? = nil, error: [String: Any]? = nil) {
        var obj: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let result { obj["result"] = result }
        if let error { obj["error"] = error }
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

/// Herramientas del MCP. También se usan desde la app para mostrar ejemplos.
struct Tools {
    let store: Store

    /// Los colores que puede llevar una etiqueta de un select.
    static let optionColors = ["gray", "brown", "orange", "yellow", "green", "blue", "purple", "pink", "red"]

    /// Las opciones de un select tal como las manda el agente: nombres sueltos (se les reparte color) o {name, color}.
    /// Se aceptan también los nombres de color de Notion («default», «blue_background»…).
    static func options(_ raw: Any?) -> [SelectOption] {
        guard let list = raw as? [Any] else { return [] }
        let palette = ["blue", "green", "orange", "purple", "pink", "red", "yellow", "brown", "gray"]
        var out: [SelectOption] = []
        for (index, item) in list.enumerated() {
            var name = "", color = ""
            if let text = item as? String { name = text }
            else if let dict = item as? [String: Any] { name = dict["name"] as? String ?? ""; color = (dict["color"] as? String ?? "").lowercased() }
            for tail in ["_background", "_bg"] where color.hasSuffix(tail) { color.removeLast(tail.count) }
            if color == "default" { color = "gray" }
            if color == "teal" { color = "green" }
            guard !name.isEmpty, !out.contains(where: { $0.name == name }) else { continue }
            out.append(SelectOption(name: name, color: optionColors.contains(color) ? color : palette[index % palette.count]))
        }
        return out
    }

    // MARK: Definiciones (JSON Schema)

    static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ title: String, _ desc: String, _ props: [String: Any], required: [String] = [], readOnly: Bool = false) -> [String: Any] {
            var t: [String: Any] = ["name": name, "title": title, "description": desc,
                                    "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any]]
            if readOnly { t["annotations"] = ["readOnlyHint": true] }
            return t
        }
        let str: [String: Any] = ["type": "string"]
        func s(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
        func n(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
        let types = PropType.allCases.map(\.rawValue)
        let optionColors = Tools.optionColors
        let pid = s("id de la página (o su título exacto)")
        return [
            tool("outline", "Índice de páginas", "Árbol de páginas con sus ids. Sin `from` empieza desde la raíz, y antes van los favoritos del usuario (las páginas que tiene arriba en la barra lateral).",
                 ["from": s("id o título de la página desde la que listar"), "depth": n("niveles (por defecto 3)")], readOnly: true),
            tool("search", "Buscar", "Busca en títulos, contenido y propiedades. Con varias palabras encuentra las páginas que las tienen todas, vayan o no seguidas. Devuelve id, ruta y un fragmento.",
                 ["query": str, "limit": n("máximo de resultados (10)")], required: ["query"], readOnly: true),
            tool("read_page", "Leer página", "Contenido Markdown de una página. Si es una base de datos devuelve sus propiedades y filas como tabla. Una página muy larga llega por partes: la respuesta dice cuántas hay y se piden con `part`.",
                 ["id": pid, "limit": n("máximo de filas si es base de datos (50)"), "part": n("qué parte de una página larga (1, 2…)")], required: ["id"], readOnly: true),
            tool("set_property", "Propiedades de una base de datos",
                 "Añade, renombra o quita una propiedad (columna) de una base de datos que ya existe. action=add necesita `type` (y `options` si es select); action=rename necesita `new_name`; action=remove la quita junto con sus valores. La propiedad de tipo title no se puede quitar.",
                 ["database": pid, "action": ["type": "string", "enum": ["add", "rename", "remove"]] as [String: Any],
                  "property": s("nombre de la propiedad"), "new_name": str,
                  "type": ["type": "string", "enum": PropType.allCases.map(\.rawValue).filter { $0 != "title" }] as [String: Any],
                  "options": ["type": "array", "items": [:] as [String: Any], "description": "para select: nombres, o {name, color}"] as [String: Any]],
                 required: ["database", "action", "property"]),
            tool("create_page", "Crear página", "Crea una página con contenido Markdown. Sin `parent` va a la raíz.",
                 ["title": str, "parent": s("id o título de la página padre"), "content": s("Markdown"), "icon": s("un emoji"),
                  "icon_image": s("en vez de un emoji: ruta completa en el Mac de una imagen para usarla de icono")], required: ["title"]),
            tool("update_page", "Editar página", "Cambia título, icono o contenido. Para tocar SOLO un trozo, sin reenviar la página: `find` + `replace` cambia un texto por otro (tiene que coincidir letra por letra con lo que da read_page y salir una sola vez; `all`=true cambia todas las veces; `replace` vacío lo borra), y `section` + `content` cambia lo que hay bajo un título (el título se queda; con mode=append lo añade al final de esa sección). Sin `find` ni `section`: mode=append añade el Markdown al final de la página (por defecto) y mode=replace sustituye toda la página. Antes de cada cambio de contenido se guarda una copia: `page_history` las enseña y `restore_page` vuelve a una. El icono es un emoji (`icon`) o una imagen del Mac (`icon_image`, ruta completa).",
                 ["id": pid, "title": str, "icon": str, "icon_image": s("ruta completa en el Mac de una imagen para usarla de icono"), "content": s("Markdown"), "mode": ["type": "string", "enum": ["append", "replace"]] as [String: Any],
                  "find": s("texto exacto que hay ahora en la página"), "replace": s("texto que lo sustituye (vacío = borrarlo)"), "all": ["type": "boolean", "description": "cambiar todas las apariciones de `find`"] as [String: Any],
                  "section": s("título de la sección (sin las almohadillas) cuyo contenido se cambia")], required: ["id"]),
            tool("edit_table", "Editar una tabla del texto", "Cambia una tabla Markdown que está escrita dentro de una página (no una base de datos: para esas, upsert_row), sin reenviar la página. La fila se señala con `row`: el texto de su primera celda, o su número (1 = la primera fila bajo la cabecera). Una celda: `column` + `value`. Varias celdas de la fila: `values` {\"Columna\": \"valor\"}. Fila nueva al final: add=true con `values`. Quitar la fila: remove=true. Si la página tiene varias tablas y no queda claro cuál, la respuesta las numera y se repite con `table`.",
                 ["id": pid, "row": s("texto de la primera celda de la fila, o su número"), "column": s("nombre de la columna"), "value": s("nuevo contenido de la celda"),
                  "values": ["type": "object", "description": "{\"Columna\": \"valor\"} para varias celdas"] as [String: Any],
                  "add": ["type": "boolean", "description": "añadir una fila nueva con `values`"] as [String: Any],
                  "remove": ["type": "boolean", "description": "quitar la fila"] as [String: Any],
                  "table": n("qué tabla de la página (1 = la primera)")], required: ["id"]),
            tool("page_history", "Versiones anteriores de una página", "Lista las copias guardadas de una página (la app guarda una antes de cada cambio grande), de la más reciente a la más antigua. Con `version` devuelve el contenido de esa copia, para comprobarlo antes de restaurar.",
                 ["id": pid, "version": s("identificador de la versión, tal como sale en la lista")], required: ["id"], readOnly: true),
            tool("restore_page", "Volver a una versión anterior", "Devuelve una página a una de sus copias guardadas (ver page_history). Lo que había justo antes de restaurar también queda guardado como versión, así que se puede deshacer.",
                 ["id": pid, "version": s("identificador de la versión")], required: ["id", "version"]),
            tool("move_page", "Mover página", "Mueve una página dentro de otra. Sin `parent` va a la raíz.",
                 ["id": pid, "parent": s("id o título del nuevo padre (vacío = raíz)")], required: ["id"]),
            tool("project_access", "Enlaces de una página",
                 "Apunta en una página un enlace suyo: una web (https://…), o una carpeta, archivo o programa del Mac (ruta completa). Cada enlace es un bloque dentro de la página, en su cubo «Enlaces web» o «Enlaces locales» (si no existe, se crea arriba). `name` es cómo se verá. Con `remove` quita el enlace que coincida con ese nombre o destino. Solo apunta dónde está cada cosa: no abre, copia ni borra nada. Una llamada por enlace. Sirve para que una página haga de centro de un proyecto.",
                 ["id": pid, "target": s("dirección web o ruta completa en el Mac"), "name": s("nombre que se verá (opcional)"), "remove": s("nombre o destino del acceso a quitar")], required: ["id"]),
            tool("archive_page", "Archivar página", "Archiva (oculta sin borrar) una página y lo que contiene. restore=true la devuelve.",
                 ["id": pid, "restore": ["type": "boolean"]], required: ["id"]),
            tool("create_database", "Crear base de datos",
                 "Crea una base de datos. `title` puede ir vacío (queda «Sin título»). La propiedad de tipo title es el nombre de cada fila (se crea «Nombre» si falta). Tipos: \(types.joined(separator: ", ")). Cada opción de un select es su nombre o, para darle color, {\"name\": …, \"color\": …} con uno de: \(optionColors.joined(separator: ", ")).",
                 ["title": str, "parent": str, "icon": str, "icon_image": s("ruta completa en el Mac de una imagen para usarla de icono"),
                  "properties": ["type": "array", "items": ["type": "object", "properties": [
                    "name": str, "type": ["type": "string", "enum": types] as [String: Any],
                    "options": ["type": "array", "items": [:] as [String: Any], "description": "nombres, o {name, color}"] as [String: Any]] as [String: Any],
                    "required": ["name", "type"]] as [String: Any]] as [String: Any]]),
            tool("set_options", "Opciones de una propiedad",
                 "Fija las opciones (etiquetas) de una propiedad select o multi_select de una base de datos, con su color. Las que ya existen y no se nombran se conservan. Colores: \(optionColors.joined(separator: ", ")).",
                 ["database": pid, "property": s("nombre de la propiedad"),
                  "options": ["type": "array", "items": ["type": "object", "properties": ["name": str, "color": ["type": "string", "enum": optionColors] as [String: Any]] as [String: Any],
                                                         "required": ["name"]] as [String: Any]] as [String: Any]],
                 required: ["database", "property", "options"]),
            tool("query_database", "Consultar base de datos",
                 "Filas de una base de datos como tabla. `where` filtra por propiedades {\"Nombre de propiedad\": \"valor\"} (coincidencia parcial). `text` busca en todo.",
                 ["id": s("id o título de la base de datos"), "where": ["type": "object", "additionalProperties": str] as [String: Any], "text": str,
                  "limit": n("máximo de filas (50)"), "include_content": ["type": "boolean", "description": "añade el texto de cada fila"] as [String: Any]],
                 required: ["id"], readOnly: true),
            tool("upsert_row", "Crear o editar fila",
                 "Crea una fila (sin `row_id`) o edita una existente. `values` usa nombres de propiedad: {\"Nombre\": \"…\", \"Estado\": \"Hecho\", \"Etiquetas\": [\"a\",\"b\"]}. Las opciones nuevas se crean solas.",
                 ["database": s("id o título de la base de datos"), "row_id": str, "values": ["type": "object"], "content": s("Markdown del cuerpo de la fila (sustituye)")],
                 required: ["database", "values"]),

            tool("about", "Qué es AlvidiNote", "Explica en pocas líneas qué secciones tiene la app y qué herramienta usar para cada cosa. Llámala si dudas.", [:], readOnly: true),

            tool("calendar_list", "Calendario: ver calendarios",
                 "Sección Calendario. Lista los calendarios del usuario (hacen de etiquetas: Trabajo, Vacaciones…), cuál es el de por defecto y cuáles son de solo lectura.",
                 [:], readOnly: true),
            tool("calendar_events", "Calendario: ver eventos",
                 "Sección Calendario. Eventos entre dos fechas, con su id. Sin fechas: los próximos 30 días (o, si das `text`, desde hace un mes hasta dentro de dos años). Los que se repiten salen una sola vez.",
                 ["from": s("desde: 2027-03-01 (por defecto, hoy)"), "to": s("hasta, incluido: 2027-03-31 (por defecto, 30 días después)"),
                  "text": s("solo los que contengan este texto"), "calendar": s("solo los de este calendario (nombre)"), "limit": n("máximo de eventos (50)"),
                  "all": ["type": "boolean", "description": "incluye también festivos y cumpleaños (calendarios de solo lectura)"] as [String: Any],
                  "expand": ["type": "boolean", "description": "enseña cada repetición por separado"] as [String: Any]],
                 readOnly: true),
            tool("calendar_save_event", "Calendario: crear o cambiar evento",
                 "Sección Calendario. Crea un evento (sin `id`) o cambia uno existente (con `id`; solo cambia lo que mandes). Va al calendario del Mac y de ahí al iPhone del usuario. Ejemplo de viaje de varios días: {\"title\": \"Viaje a Lisboa\", \"start\": \"2027-03-20\", \"end\": \"2027-03-27\"}. Ejemplo con hora: {\"title\": \"Dentista\", \"start\": \"2027-01-12T17:30\"} (dura una hora si no das `end`).",
                 ["id": s("id del evento a cambiar (vacío = crear uno nuevo)"), "title": str,
                  "start": s("2027-03-20 (día entero) o 2027-03-20T19:00 (con hora)"), "end": s("último día o hora de fin, mismo formato; opcional"),
                  "all_day": ["type": "boolean", "description": "todo el día; se deduce solo si la fecha no lleva hora"] as [String: Any],
                  "calendar": s("nombre del calendario que encaje con el tema (ver calendar_list); sin él va al de por defecto"),
                  "place": s("lugar"), "notes": s("notas del evento"),
                  "alert_minutes": n("avisar tantos minutos antes (0 = a la hora, -1 = sin aviso)"),
                  "repeat": ["type": "string", "enum": ["no", "dia", "semana", "mes", "año"]] as [String: Any]]),
            tool("calendar_delete_event", "Calendario: eliminar evento",
                 "Sección Calendario. Elimina un evento por su id (lo da calendar_events). Hazlo solo si el usuario lo pide. Si el evento se repite, se elimina la serie entera y hace falta series=true.",
                 ["id": s("id del evento"), "series": ["type": "boolean", "description": "obligatorio para eliminar un evento que se repite: quita todas sus repeticiones"] as [String: Any]], required: ["id"]),

            tool("notes_list", "Notas rápidas: ver", "Sección Notas rápidas (los pósits o sticky notes de Inicio). Lista las notas con su id.", [:], readOnly: true),
            tool("notes_add", "Notas rápidas: crear",
                 "Sección Notas rápidas (sticky notes, pósits). Crea una nota corta que el usuario ve en Inicio. Para textos largos o que haya que guardar, usa `create_page`.",
                 ["text": s("lo que dice la nota"), "color": ["type": "string", "enum": ["amarillo", "rosa", "verde", "azul"]] as [String: Any]], required: ["text"]),
            tool("notes_delete", "Notas rápidas: tirar",
                 "Sección Notas rápidas. Tira una nota por su id (lo da notes_list). Para cambiar una nota: tírala y crea otra.",
                 ["id": s("id de la nota")], required: ["id"]),

            tool("notes_update", "Notas rápidas: cambiar",
                 "Sección Notas rápidas. Cambia el texto o el color de una nota por su id (lo da notes_list).",
                 ["id": s("id de la nota"), "text": s("el texto nuevo (sustituye al anterior)"),
                  "color": ["type": "string", "enum": ["amarillo", "rosa", "verde", "azul"]] as [String: Any]], required: ["id"]),

            tool("press_sources", "Prensa: ver periódicos", "Sección Prensa. Los periódicos y webs de noticias que sigue el usuario, con el grupo de cada uno.", [:], readOnly: true),
            tool("press_group", "Prensa: agrupar periódicos",
                 "Sección Prensa. Mete uno o varios periódicos en un grupo; el grupo se crea solo si no existía. Con `group` vacío, los saca de su grupo. Un grupo existe mientras tenga algún periódico.",
                 ["names": ["type": "array", "items": str, "description": "nombres de los periódicos (ver press_sources)"] as [String: Any],
                  "group": s("nombre del grupo, por ejemplo Humor; vacío para dejarlos sin grupo")], required: ["names"]),
            tool("press_news", "Prensa: leer titulares",
                 "Sección Prensa. Los últimos titulares, del más reciente al más antiguo, con su enlace.",
                 ["source": s("solo los de este periódico (nombre)"), "limit": n("máximo de titulares (15)")], readOnly: true),
            tool("press_add", "Prensa: añadir periódico",
                 "Sección Prensa. Añade un periódico o web de noticias: basta su dirección principal (marca.com). AlvidiNote busca sola dónde publica los titulares; puede tardar unos segundos.",
                 ["url": s("dirección de la web, por ejemplo marca.com"), "group": s("opcional: el grupo en el que meterlo (se crea si no existe)")], required: ["url"]),
            tool("press_remove", "Prensa: quitar periódico", "Sección Prensa. Quita un periódico por su nombre (ver press_sources).",
                 ["name": s("nombre del periódico")], required: ["name"]),

            tool("invest_list", "Inversiones: ver",
                 "Sección Inversiones. Lo que el usuario tiene en Seguimiento y en cada cartera, con su símbolo y su precio. No incluye cantidades de dinero.",
                 [:], readOnly: true),
            tool("invest_search", "Inversiones: buscar producto",
                 "Sección Inversiones. Busca una empresa, fondo, ETF o criptomoneda por nombre, símbolo o ISIN y devuelve los símbolos posibles. Úsalo antes de `invest_add` cuando haya dudas (la misma empresa cotiza en varias bolsas).",
                 ["query": s("nombre, símbolo o ISIN: Nvidia, SAN.MC, ES0113900J37…")], required: ["query"], readOnly: true),
            tool("invest_add", "Inversiones: añadir",
                 "Sección Inversiones. Apunta un producto en Seguimiento (o en una cartera, si se da `portfolio`; la cartera se crea si no existe). Con el símbolo exacto se añade ese; con un nombre, el primer resultado, y la respuesta dice cuál ha sido. Para varios productos, una llamada por cada uno.",
                 ["query": s("símbolo exacto (mejor) o nombre: NVDA, SAN.MC, Nintendo…"), "portfolio": s("opcional: nombre de la cartera; vacío = Seguimiento")], required: ["query"]),
            tool("invest_remove", "Inversiones: quitar",
                 "Sección Inversiones. Quita un producto de Seguimiento, o de una cartera si se da `portfolio`, por su símbolo o su nombre exactos (ver invest_list). Un producto de una cartera que tiene cantidades apuntadas no se quita desde aquí: lo quita el usuario en la app. No borra carteras ni apuntes de dinero.",
                 ["symbol": s("símbolo o nombre del producto (ver invest_list)"), "portfolio": s("opcional: nombre de la cartera; vacío = Seguimiento")], required: ["symbol"]),

            tool("add_image", "Páginas: añadir imagen",
                 "Añade una imagen al final de una página. La imagen se copia a los datos del usuario en su Mac, así que no depende de enlaces que caducan. `path` es la ruta completa de un archivo de este Mac o una dirección https.",
                 ["id": pid, "path": s("/Users/…/captura.png o https://…/imagen.png"), "width": n("ancho en puntos con el que se ve (opcional)")],
                 required: ["id", "path"]),

            tool("links_remove", "Enlaces: quitar",
                 "Quita un enlace guardado, por su dirección, su ruta o su nombre exacto (ver links_list). No borra la carpeta ni la web: solo el acceso.",
                 ["url": s("dirección, ruta o nombre del enlace")], required: ["url"]),

            tool("links_list", "Enlaces: ver", "Secciones Enlaces web y Enlaces locales: las webs guardadas y las carpetas del Mac del usuario.",
                 ["kind": ["type": "string", "enum": ["web", "local"]] as [String: Any]], readOnly: true),
            tool("links_add", "Enlaces: guardar",
                 "Guarda un enlace web (gmail.com, https://…) o, si empieza por / o ~, una carpeta del Mac en Enlaces locales. Las webs se pueden ordenar en grupos con `group` (links_list enseña el grupo de cada una entre corchetes); para cambiar de grupo una web ya guardada, repite la llamada con su dirección y el `group` nuevo (vacío: sin grupo).",
                 ["url": s("dirección web o ruta de una carpeta del Mac"), "title": s("nombre (opcional)"), "group": s("grupo de la web (opcional; se crea si no existe)")], required: ["url"]),
        ]
    }()

    /// Herramientas que no cambian nada: las únicas disponibles en modo solo lectura.
    // MARK: Cambios parciales del texto de una página

    private static let headingRx = try! NSRegularExpression(pattern: #"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#)

    /// Los títulos de un texto Markdown (fuera de los bloques de código): línea, nivel y nombre limpio.
    static func headings(_ lines: [String]) -> [(line: Int, level: Int, title: String)] {
        var out: [(Int, Int, String)] = [], fenced = false
        for (i, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); continue }
            guard !fenced, let m = headingRx.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { continue }
            out.append((i, m.range(at: 1).length, plain((line as NSString).substring(with: m.range(at: 2)))))
        }
        return out
    }

    /// Un texto sin sus símbolos de formato, para comparar nombres.
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\{[wh]:\d+\}\s?"#, with: "", options: .regularExpression)
        // El color de fondo de una celda («{blue} Rol») y los saltos de línea no forman parte de su texto.
        t = t.replacingOccurrences(of: #"^\s*\{(gray|brown|orange|yellow|green|teal|blue|purple|pink|red)\}\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<br\s*/?>"#, with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\{\{[a-z_]+\|(.+?)\}\}"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "~~", "`", "*"] { t = t.replacingOccurrences(of: mark, with: "") }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Cambia (o alarga) lo que hay bajo un título, hasta el siguiente título de su nivel o superior.
    static func replaceSection(_ content: String, title: String, with body: String, append: Bool) throws -> String {
        var lines = content.components(separatedBy: "\n")
        let all = headings(lines)
        let wanted = norm(plain(title.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)))
        let found = all.filter { norm($0.title) == wanted }
        if found.isEmpty {
            let names = all.prefix(40).map { "«\($0.title)»" }.joined(separator: ", ")
            throw StoreError("No hay ninguna sección titulada «\(title)»." + (names.isEmpty ? " La página no tiene títulos: usa `find` + `replace`." : " Las que hay: \(names)."))
        }
        if found.count > 1 { throw StoreError("Hay \(found.count) secciones tituladas «\(title)». Para tocar una de ellas usa `find` + `replace` con un trozo de su texto.") }
        let head = found[0]
        let end = all.first { $0.line > head.line && $0.level <= head.level }?.line ?? lines.count
        var fresh = body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        // Si el texto nuevo trae otra vez el mismo título, no se repite.
        if let first = fresh.first, let again = headings([first]).first, norm(again.title) == wanted { fresh.removeFirst() }
        while fresh.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { fresh.removeFirst() }
        var kept: [String] = []
        if append {
            kept = Array(lines[(head.line + 1)..<end])
            while kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeLast() }
            while kept.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeFirst() }
            if !kept.isEmpty, !fresh.isEmpty { kept.append("") }
        }
        var block = [""] + kept + fresh
        if end < lines.count { block.append("") }
        lines.replaceSubrange((head.line + 1)..<end, with: block)
        return lines.joined(separator: "\n")
    }

    /// Las celdas de una fila de tabla tal como están escritas (con sus barras escapadas).
    static func rawCells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = [], cur = "", escaped = false
        for ch in t {
            if escaped { cur.append(ch); escaped = false; continue }
            if ch == "\\" { cur.append(ch); escaped = true; continue }
            if ch == "|" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(ch)
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    private struct TextTable { var header: Int; var rows: [Int]; var names: [String]; var under: String }

    private static func textTables(_ lines: [String]) -> [TextTable] {
        var out: [TextTable] = [], fenced = false, last = "", i = 0
        func isRow(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
        func isRule(_ l: String) -> Bool {
            let cells = rawCells(l)
            return isRow(l) && !cells.isEmpty && cells.allSatisfy { $0.range(of: #"^:?-{2,}:?$"#, options: .regularExpression) != nil }
        }
        let titles = Dictionary(uniqueKeysWithValues: headings(lines).map { ($0.line, $0.title) })
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); i += 1; continue }
            if let t = titles[i] { last = t }
            if !fenced, isRow(line), i + 1 < lines.count, isRule(lines[i + 1]) {
                var rows: [Int] = [], j = i + 2
                while j < lines.count, isRow(lines[j]) { rows.append(j); j += 1 }
                out.append(TextTable(header: i, rows: rows, names: rawCells(line).map(plain), under: last))
                i = j
                continue
            }
            i += 1
        }
        return out
    }

    /// Cambia celdas, añade o quita una fila en una tabla escrita dentro del texto. Devuelve el texto nuevo y qué se hizo.
    static func editTable(_ content: String, table: Int?, row: String?, values: [(String, String)], add: Bool, remove: Bool) throws -> (String, String) {
        var lines = content.components(separatedBy: "\n")
        let tables = textTables(lines)
        if tables.isEmpty { throw StoreError("Esa página no tiene ninguna tabla escrita en el texto. Si es una base de datos, sus filas se cambian con upsert_row.") }
        func describe(_ i: Int) -> String {
            let t = tables[i]
            return "\(i + 1)) " + (t.under.isEmpty ? "" : "bajo «\(t.under)», ") + "columnas: " + t.names.joined(separator: " | ") + " (\(t.rows.count) filas)"
        }
        func column(_ t: TextTable, _ name: String) -> Int? { t.names.firstIndex { norm($0) == norm(plain(name)) } }
        func rowIndex(_ t: TextTable, _ key: String) -> [Int] {
            if let n = Int(key.trimmingCharacters(in: .whitespaces)), n >= 1, n <= t.rows.count { return [n - 1] }
            let q = norm(plain(key))
            let firsts = t.rows.map { norm(plain(rawCells(lines[$0]).first ?? "")) }
            let exact = firsts.indices.filter { firsts[$0] == q }
            return exact.isEmpty ? firsts.indices.filter { firsts[$0].contains(q) } : exact
        }
        if !add, !remove, values.isEmpty { throw StoreError("Falta decir qué cambiar: `column` + `value`, o `values`, o add=true, o remove=true.") }
        if !add, row == nil { throw StoreError("Falta `row`: el texto de la primera celda de la fila, o su número.") }
        var candidates = Array(tables.indices)
        if let table {
            guard table >= 1, table <= tables.count else { throw StoreError("La página tiene \(tables.count) tablas:\n" + tables.indices.map(describe).joined(separator: "\n")) }
            candidates = [table - 1]
        } else {
            let withColumns = candidates.filter { i in values.allSatisfy { column(tables[i], $0.0) != nil } }
            if !withColumns.isEmpty { candidates = withColumns }
            if !add, let row {
                let withRow = candidates.filter { !rowIndex(tables[$0], row).isEmpty }
                if !withRow.isEmpty { candidates = withRow }
            }
            if candidates.count > 1 { throw StoreError("No queda claro en qué tabla. Repite con `table`:\n" + candidates.map(describe).joined(separator: "\n")) }
        }
        let ti = candidates[0], t = tables[ti]
        for (name, _) in values where column(t, name) == nil {
            throw StoreError("La tabla \(ti + 1) no tiene la columna «\(name)». Sus columnas: " + t.names.joined(separator: " | "))
        }
        func escape(_ v: String) -> String { v.replacingOccurrences(of: "\\|", with: "|").replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>") }
        func write(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        if add {
            var cells = Array(repeating: "", count: t.names.count)
            for (name, value) in values { cells[column(t, name)!] = escape(value) }
            lines.insert(write(cells), at: (t.rows.last ?? t.header + 1) + 1)
            return (lines.joined(separator: "\n"), "Tabla \(ti + 1): fila nueva al final (\(t.rows.count + 1) filas).")
        }
        let hits = rowIndex(t, row ?? "")
        if hits.isEmpty {
            let firsts = t.rows.prefix(40).map { "«" + plain(rawCells(lines[$0]).first ?? "") + "»" }.joined(separator: ", ")
            throw StoreError("En la tabla \(ti + 1) no hay ninguna fila «\(row ?? "")». Sus filas empiezan por: \(firsts).")
        }
        if hits.count > 1 { throw StoreError("En la tabla \(ti + 1) hay \(hits.count) filas que casan con «\(row ?? "")». Señálala por su número: " + hits.map { "\($0 + 1)" }.joined(separator: ", ") + ".") }
        let at = t.rows[hits[0]]
        let name = plain(rawCells(lines[at]).first ?? "")
        if remove {
            lines.remove(at: at)
            return (lines.joined(separator: "\n"), "Tabla \(ti + 1): quitada la fila «\(name)».")
        }
        var cells = rawCells(lines[at])
        while cells.count < t.names.count { cells.append("") }
        var done: [String] = []
        for (col, value) in values {
            let c = column(t, col)!
            done.append("\(t.names[c]): «\(plain(cells[c]))» → «\(value)»")
            cells[c] = escape(value)
        }
        lines[at] = write(cells)
        return (lines.joined(separator: "\n"), "Tabla \(ti + 1), fila «\(name)»: " + done.joined(separator: "; ") + ".")
    }

    static let readOnlyNames: Set<String> = ["outline", "search", "read_page", "page_history", "query_database", "about", "calendar_list", "calendar_events", "notes_list", "links_list", "press_sources", "press_news"]

    /// Las páginas bloqueadas por el usuario no se tocan.
    func checkUnlocked(_ id: String) throws {
        let meta = try store.get(id).meta
        if meta.isLocked {
            throw StoreError("«\(meta.displayTitle)» está bloqueada. Solo el usuario puede desbloquearla, desde AlvidiNote (menú ⋯ de la página). Puedes leerla, pero no cambiarla.")
        }
    }

    /// Acepta un id o, si no existe, el título exacto de una página: así un agente no tiene que buscar antes.
    func resolveId(_ raw: String) throws -> String {
        let key = raw.trimmingCharacters(in: CharacterSet(charactersIn: " []\n\t"))
        if store.exists(key) { return key }
        let q = norm(key)
        let named = store.list().filter { norm($0.title) == q }
        // Primero las que están a la vista; las archivadas solo si no hay otra.
        let matches = named.contains { !$0.archived } ? named.filter { !$0.archived } : named
        if matches.count == 1 { return matches[0].id }
        if matches.count > 1 {
            let list = matches.prefix(8).map { m -> String in
                let path = store.ancestors(m.id).map(\.displayTitle).joined(separator: " › ")
                return "[\(m.id)]" + (path.isEmpty ? " en la raíz" : " en \(path)")
            }.joined(separator: "; ")
            throw StoreError("Hay \(matches.count) páginas llamadas «\(key)». Repite la llamada con el id de la que quieras: \(list)")
        }
        throw StoreError("No hay ninguna página con el id o el título «\(key)». Usa `search` (o `outline`) para encontrar su id.")
    }

    // MARK: Formato

    func label(_ p: PageMeta) -> String { (p.emoji.map { $0 + " " } ?? "") + p.displayTitle }

    func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }

    func schemaLine(_ db: PageMeta) -> String {
        (db.schema ?? []).map { p in
            let opts = (p.options ?? []).isEmpty ? "" : ": " + (p.options ?? []).map(\.name).joined(separator: "/")
            return "\(p.name) (\(p.type.rawValue)\(opts))"
        }.joined(separator: ", ")
    }

    func table(_ db: PageMeta, _ rows: [PageMeta], limit: Int) -> String {
        let schema = db.schema ?? []
        let cols = schema.filter { $0.type != .title }
        let head = ["id", schema.first { $0.type == .title }?.name ?? "Nombre"] + cols.map(\.name)
        var lines = ["| " + head.joined(separator: " | ") + " |", "|" + head.map { _ in "---" }.joined(separator: "|") + "|"]
        for r in rows.prefix(limit) {
            lines.append("| " + ([r.id, cell(r.displayTitle)] + cols.map { cell(r.props?[$0.id]?.display ?? "") }).joined(separator: " | ") + " |")
        }
        if rows.count > limit { lines.append("\n…y \(rows.count - limit) filas más (usa query_database con filtros o un límite mayor).") }
        return lines.joined(separator: "\n")
    }

    func findProp(_ schema: [PropDef], _ key: String) -> PropDef? {
        schema.first { norm($0.name) == norm(key) || $0.id == key }
    }

    func outline(from: String?, depth: Int) -> String {
        let everything = store.list()
        let all = everything.filter { !$0.archived }
        let byParent = Dictionary(grouping: all, by: { $0.parent ?? "" })
        var lines: [String] = []
        func walk(_ id: String?, _ level: Int) {
            guard level < depth else { return }
            for p in byParent[id ?? ""] ?? [] {
                let kids = byParent[p.id]?.count ?? 0
                let extra = p.isDatabase ? " (base de datos, \(kids) filas)" : ""
                lines.append(String(repeating: "  ", count: level) + "- \(label(p)) [\(p.id)]\(extra)")
                if !p.isDatabase { walk(p.id, level + 1) }
            }
        }
        walk(from, 0)
        if lines.isEmpty { return from == nil ? "El cuaderno está vacío. Crea la primera página con create_page." : "(sin subpáginas)" }
        // Desde la raíz, primero los favoritos (están en organizacion.json; solo los pone el usuario, desde la app).
        if from == nil {
            let favorites = FavoriteList.visible(FavoriteList.read(dataDir: store.root), in: everything)
            if !favorites.isEmpty {
                return "Favoritos del usuario (arriba en su barra lateral):\n" + favorites.map { "- \(label($0)) [\($0.id)]" }.joined(separator: "\n")
                    + "\n\nTodas las páginas:\n" + lines.joined(separator: "\n")
            }
        }
        return lines.joined(separator: "\n")
    }

    func readPage(_ id: String, limit: Int) throws -> String {
        let page = try store.get(id)
        var out = ["# " + label(page.meta)]
        var meta = ["id: \(id)"]
        let path = store.ancestors(id)
        if !path.isEmpty { meta.append("ruta: " + path.map(\.displayTitle).joined(separator: " › ")) }
        if page.meta.archived { meta.append("ARCHIVADA") }
        meta.append("editada: " + String(page.meta.updated.prefix(16)).replacingOccurrences(of: "T", with: " "))
        out.append(meta.joined(separator: " · "))
        let links = page.content.components(separatedBy: "\n").compactMap { line -> String? in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("<!-- enlace: "), l.hasSuffix(" -->") else { return nil }
            return "- " + String(l.dropFirst(13).dropLast(4)).replacingOccurrences(of: " | ", with: ": ")
        }
        if !links.isEmpty {
            out.append("ENLACES de esta página (webs, y carpetas o programas del Mac del usuario; solo para saber dónde está cada cosa):\n" + links.joined(separator: "\n"))
        }
        if let pid = page.meta.parent, let parent = try? store.get(pid), parent.meta.isDatabase {
            let props = (parent.meta.schema ?? []).filter { $0.type != .title }.map { "- \($0.name): \(page.meta.props?[$0.id]?.display ?? "—")" }
            if !props.isEmpty { out.append(props.joined(separator: "\n")) }
        }
        if page.meta.isDatabase {
            out.append("Propiedades: " + schemaLine(page.meta))
            if let saved = DbRules.describe(page.meta.view, schema: page.meta.schema ?? []) { out.append(saved) }
            let c = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.isEmpty { out.append(c) }
            let rows = store.children(of: id)
            out.append(rows.isEmpty ? "(sin filas)" : table(page.meta, rows, limit: limit))
            if let cfg = page.meta.view?.budget {
                let t = Budget.total(rows, cfg)
                out.append("Total al año: \(Budget.euros(t.yearly)) · media al mes: \(Budget.euros(t.yearly / 12)) · \(t.activeCount) gastos activos")
            }
            return out.joined(separator: "\n\n")
        }
        var c = page.content.trimmingCharacters(in: .whitespacesAndNewlines)
        // Las bases de datos insertadas se muestran con su nombre e id para poder consultarlas.
        c = c.replacingOccurrences(of: #"<!-- base:([A-Za-z0-9_-]+) -->"#, with: "[Base de datos insertada: $1 — usa query_database con ese id]", options: .regularExpression)
        // Los enlaces a subpáginas se muestran con su título.
        let linkRx = try! NSRegularExpression(pattern: #"<!-- pagina:([A-Za-z0-9_-]+)(?: [a-z]+)? -->"#)
        for m in linkRx.matches(in: c, range: NSRange(location: 0, length: (c as NSString).length)).reversed() {
            let pid = (c as NSString).substring(with: m.range(at: 1))
            let name = (try? store.get(pid)).map { label($0.meta) } ?? "página que ya no existe"
            c = (c as NSString).replacingCharacters(in: m.range, with: "→ \(name) [\(pid)]")
        }
        out.append(c.isEmpty ? "(página vacía)" : c)
        let kids = store.children(of: id)
        if !kids.isEmpty {
            out.append("Subpáginas:\n" + kids.map { "- \(label($0)) [\($0.id)]\($0.isDatabase ? " (base de datos)" : "")" }.joined(separator: "\n"))
        }
        let fans = store.pagesLinking(to: id)
        if !fans.isEmpty {
            out.append("Enlazan aquí (páginas con un enlace a esta en su texto):\n" + fans.map { "- \(label($0)) [\($0.id)]" }.joined(separator: "\n"))
        }
        return out.joined(separator: "\n\n")
    }

    // MARK: Llamadas

    func call(_ name: String, _ a: [String: Any]) throws -> String {
        func str(_ k: String) -> String? { (a[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func int(_ k: String, _ d: Int) -> Int { (a[k] as? NSNumber)?.intValue ?? Int(a[k] as? String ?? "") ?? d }
        func need(_ k: String) throws -> String {
            guard let v = str(k) else { throw StoreError("Falta el parámetro «\(k)».") }
            return v
        }
        // Parámetros que señalan una página: id o título exacto.
        func page(_ k: String) throws -> String { try resolveId(try need(k)) }
        func optPage(_ k: String) throws -> String? { try str(k).map { try resolveId($0) } }
        /// Si viene `icon_image`, la app guarda esa imagen con los datos y se usa de icono.
        func iconImage() throws -> String? {
            guard let path = str("icon_image") else { return nil }
            let saved = try AgentBridge.ask(root: store.root, op: "attach", args: ["path": path], queueable: false)
            return "adjunto:" + (saved as NSString).lastPathComponent
        }

        if !Tools.readOnlyNames.contains(name), AppSettings.mcpReadOnly {
            throw StoreError("El cuaderno está en modo solo lectura para los agentes. El usuario puede cambiarlo en AlvidiNote › Opciones › Agentes.")
        }

        switch name {
        case "outline":
            return outline(from: try optPage("from"), depth: max(1, min(8, int("depth", 3))))

        case "search":
            let hits = store.search(try need("query"), limit: max(1, min(50, int("limit", 10))))
            if hits.isEmpty { return "Sin resultados." }
            return hits.map { h in
                let path = store.ancestors(h.meta.id).map(\.displayTitle).joined(separator: " › ")
                return "- \(label(h.meta)) [\(h.meta.id)]" + (path.isEmpty ? "" : " — \(path)") + (h.meta.archived ? " (archivada)" : "")
                    + (h.snippet.isEmpty ? "" : "\n  \(h.snippet)")
            }.joined(separator: "\n")

        case "read_page":
            let full = try readPage(try page("id"), limit: max(1, min(500, int("limit", 50))))
            // Una página larga se entrega por partes, cortadas por líneas, para no llenar la conversación de golpe.
            let size = 14000
            guard full.count > size + 2000 || a["part"] != nil else { return full }
            var parts: [String] = [], current = ""
            for line in full.components(separatedBy: "\n") {
                if current.count + line.count > size, !current.isEmpty { parts.append(current); current = "" }
                current += (current.isEmpty ? "" : "\n") + line
            }
            if !current.isEmpty { parts.append(current) }
            let wanted = min(max(1, int("part", 1)), parts.count)
            let note = parts.count == 1 ? "" : "[Parte \(wanted) de \(parts.count)." + (wanted < parts.count ? " Para seguir, pide read_page con part=\(wanted + 1)." : " Es la última.") + "]\n\n"
            return note + parts[wanted - 1]

        case "set_property":
            let id = try page("database")
            try checkUnlocked(id)
            let db = try store.get(id)
            guard db.meta.isDatabase else { throw StoreError("«\(db.meta.displayTitle)» no es una base de datos.") }
            var schema = db.meta.schema ?? []
            let name = try need("property")
            let action = try need("action")
            var done = ""
            switch action {
            case "add":
                guard findProp(schema, name) == nil else { throw StoreError("Ya hay una propiedad «\(name)». Las que hay: \(schemaLine(db.meta))") }
                guard let type = PropType(rawValue: str("type") ?? ""), type != .title else { throw StoreError("Falta «type» (uno de: \(PropType.allCases.map(\.rawValue).filter { $0 != "title" }.joined(separator: ", "))).") }
                var def = PropDef(id: slugify(name) + "_" + String(UUID().uuidString.prefix(4)).lowercased(), name: name, type: type, options: nil)
                if type == .select || type == .multiSelect { def.options = Self.options(a["options"]) }
                schema.append(def)
                done = "Añadida la propiedad «\(name)» (\(type.rawValue))"
            case "rename":
                guard let i = schema.firstIndex(where: { norm($0.name) == norm(name) || $0.id == name }) else { throw StoreError("No hay ninguna propiedad «\(name)». Las que hay: \(schemaLine(db.meta))") }
                let fresh = try need("new_name")
                guard findProp(schema, fresh) == nil || norm(fresh) == norm(schema[i].name) else { throw StoreError("Ya hay otra propiedad «\(fresh)».") }
                schema[i].name = fresh
                done = "«\(name)» ahora se llama «\(fresh)»"
            case "remove":
                guard let i = schema.firstIndex(where: { norm($0.name) == norm(name) || $0.id == name }) else { throw StoreError("No hay ninguna propiedad «\(name)». Las que hay: \(schemaLine(db.meta))") }
                guard schema[i].type != .title else { throw StoreError("«\(schema[i].name)» es el nombre de cada fila y no se puede quitar.") }
                let gone = schema.remove(at: i)
                for row in store.children(of: id, includeArchived: true) where row.props?[gone.id] != nil {
                    try store.update(row.id) { $0.meta.props?[gone.id] = nil }
                }
                done = "Quitada la propiedad «\(gone.name)» y sus valores"
            default:
                throw StoreError("No entiendo action=«\(action)». Valen: add, rename, remove.")
            }
            let saved = try store.update(id) { $0.meta.schema = schema }
            return done + ". Propiedades ahora: " + schemaLine(saved.meta)

        case "create_page":
            let parent = try optPage("parent")
            if let parent, (try store.get(parent)).meta.isDatabase {
                throw StoreError("Eso es una base de datos: para añadirle una fila usa upsert_row con database=\(parent).")
            }
            let p = try store.create(title: a["title"] as? String ?? "", parent: parent, icon: try iconImage() ?? str("icon"), content: a["content"] as? String ?? "")
            return "Creada: \(label(p.meta)) [\(p.meta.id)]"

        case "update_page":
            let id = try page("id")
            try checkUnlocked(id)
            let picture = try iconImage()
            var note = ""
            // Antes de tocar el contenido se guarda una copia, para poder volver atrás (page_history, restore_page).
            if a["content"] != nil || a["find"] != nil { store.checkpoint(id) }
            let p = try store.update(id) { page in
                if let t = a["title"] as? String { page.meta.title = t }
                if let i = a["icon"] as? String { page.meta.icon = i.isEmpty ? nil : i }
                if let picture { page.meta.icon = picture }
                if let find = a["find"] as? String, !find.isEmpty {
                    guard let with = a["replace"] as? String else { throw StoreError("Con `find` hace falta `replace` (puede ir vacío para borrar ese texto).") }
                    let count = page.content.components(separatedBy: find).count - 1
                    if count == 0 { throw StoreError("No encuentro ese texto en «\(page.meta.displayTitle)». Tiene que coincidir letra por letra con lo que devuelve read_page, símbolos de Markdown, espacios y saltos de línea incluidos. Prueba con un trozo más corto.") }
                    if count > 1, (a["all"] as? Bool) != true { throw StoreError("Ese texto sale \(count) veces. Alarga `find` con algo de lo que tiene alrededor para que sea único, o pon all=true para cambiarlas todas.") }
                    page.content = page.content.replacingOccurrences(of: find, with: with)
                    note = count == 1 ? " (1 cambio)" : " (\(count) cambios)"
                } else if let section = str("section") {
                    guard let c = a["content"] as? String else { throw StoreError("Con `section` hace falta `content`: lo que va bajo ese título.") }
                    page.content = try Self.replaceSection(page.content, title: section, with: c, append: (a["mode"] as? String) == "append")
                    note = " (sección «\(section)»)"
                } else if let c = a["content"] as? String {
                    if (a["mode"] as? String) == "replace" { page.content = c }
                    else { page.content = (page.content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + c).trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            return "Guardada: \(label(p.meta)) [\(id)]" + note

        case "edit_table":
            let id = try page("id")
            try checkUnlocked(id)
            let before = try store.get(id)
            if before.meta.isDatabase { throw StoreError("«\(before.meta.displayTitle)» es una base de datos: sus filas se cambian con upsert_row.") }
            var values: [(String, String)] = []
            if let column = str("column") { values.append((column, a["value"] as? String ?? "")) }
            if let many = a["values"] as? [String: Any] { for (k, v) in many.sorted(by: { $0.key < $1.key }) { values.append((k, (v as? String) ?? "\(v)")) } }
            let rowKey = str("row") ?? (a["row"] as? NSNumber).map { "\($0.intValue)" }
            let (content, done) = try Self.editTable(before.content, table: a["table"] == nil ? nil : int("table", 0), row: rowKey, values: values,
                                                     add: (a["add"] as? Bool) == true, remove: (a["remove"] as? Bool) == true)
            store.checkpoint(id)
            try store.update(id) { $0.content = content }
            return "Guardada: \(label(before.meta)) [\(id)]. " + done

        case "page_history":
            let id = try page("id")
            let meta = try store.get(id).meta
            if let v = str("version") {
                let old = try store.version(id, v.trimmingCharacters(in: CharacterSet(charactersIn: " []")))
                let c = old.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let cut = c.count > 16000 ? String(c.prefix(16000)) + "\n\n[…sigue: la versión tiene \(c.count) letras]" : c
                return "Versión \(v) de «\(meta.displayTitle)» (título entonces: «\(old.meta.displayTitle)»):\n\n" + (cut.isEmpty ? "(vacía)" : cut)
            }
            let versions = store.history(id)
            if versions.isEmpty { return "«\(meta.displayTitle)» no tiene versiones guardadas todavía." }
            let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "d MMM yyyy, HH:mm"
            return "Versiones de «\(meta.displayTitle)» (\(versions.count)), de la más reciente a la más antigua:\n"
                + versions.prefix(40).map { "- \(f.string(from: $0.date)) [\($0.id)]" }.joined(separator: "\n")
                + "\n\nPara ver una: page_history con `version`. Para volver a ella: restore_page."

        case "restore_page":
            let id = try page("id")
            try checkUnlocked(id)
            let v = try need("version").trimmingCharacters(in: CharacterSet(charactersIn: " []"))
            let p = try store.restore(id, version: v)
            return "«\(p.meta.displayTitle)» ha vuelto a la versión \(v). Lo que había justo antes también queda guardado en page_history."

        case "move_page":
            let id = try page("id")
            try checkUnlocked(id)
            let parent = try optPage("parent")
            let siblings = store.children(of: parent, includeArchived: true)
            let p = try store.update(id) { $0.meta.parent = parent; $0.meta.order = (siblings.map(\.order).max() ?? 0) + 1 }
            return "Movida: \(label(p.meta)) → " + (parent.flatMap { try? store.get($0) }.map { label($0.meta) } ?? "raíz")

        case "project_access":
            let id = try page("id")
            try checkUnlocked(id)
            let before = try store.get(id)
            if before.meta.isDatabase || before.meta.isWhiteboard { throw StoreError("Los enlaces se apuntan en una página normal.") }
            var lines = before.content.components(separatedBy: "\n")
            var done: [String] = []
            if let raw = a["remove"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                let q = raw.trimmingCharacters(in: .whitespaces).lowercased()
                let count = lines.count
                lines.removeAll { line in
                    let l = line.trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix("<!-- enlace: "), l.hasSuffix(" -->") else { return false }
                    let parts = String(l.dropFirst(13).dropLast(4)).components(separatedBy: " | ")
                    return parts.first?.lowercased() == q || parts.last?.lowercased() == q
                }
                if lines.count == count { throw StoreError("Esa página no tiene ningún enlace «\(raw)». Léela con `read_page` para ver los que tiene.") }
                done.append("enlace quitado")
            }
            if let raw = a["target"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                var target = raw.trimmingCharacters(in: .whitespaces)
                var web = target.hasPrefix("http://") || target.hasPrefix("https://")
                if !web {
                    target = (target as NSString).expandingTildeInPath
                    // Una web escrita sin https:// («github.com/usuario/repo»).
                    if !target.hasPrefix("/") {
                        guard target.contains("."), !target.contains(" ") else { throw StoreError("«\(raw)» no es una dirección web ni una ruta completa del Mac (tiene que empezar por / o por https://).") }
                        target = "https://" + target
                        web = true
                    } else if !FileManager.default.fileExists(atPath: target) {
                        throw StoreError("No existe «\(target)» en este Mac. Comprueba la ruta completa.")
                    }
                }
                var name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                if !web {
                    // Lo del Mac se llama como se llama de verdad: el usuario no quiere apodos en sus carpetas y archivos.
                    let last = (target as NSString).lastPathComponent
                    name = last.hasSuffix(".app") ? String(last.dropLast(4)) : last
                } else if name.isEmpty {
                    name = (URL(string: target)?.host ?? target).replacingOccurrences(of: "www.", with: "")
                }
                name = name.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "-->", with: "")
                let line = "<!-- enlace: \(name) | \(target) -->"
                if let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix(" | \(target) -->") && $0.contains("<!-- enlace: ") }) {
                    lines[i] = line
                    done.append("enlace actualizado: \(name)")
                } else {
                    // Van a su cubo («Enlaces web» o «Enlaces locales»); si la página no lo tiene, se crea arriba.
                    let cube = "<!-- cubo: " + (web ? "Enlaces web" : "Enlaces locales") + " -->"
                    if let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == cube }) {
                        lines.insert(contentsOf: ["", line], at: i + 1)
                    } else {
                        lines.insert(contentsOf: [cube, "", line, "", "<!-- /cubo -->", ""], at: 0)
                    }
                    done.append("enlace añadido: \(name)")
                }
            }
            let text = lines.joined(separator: "\n")
            var p = before
            if !done.isEmpty { p = try store.update(id) { $0.content = text } }
            let total = text.components(separatedBy: "\n").filter { $0.contains("<!-- enlace: ") }.count
            return "\(label(p.meta)): " + (done.isEmpty ? "sin cambios" : done.joined(separator: ", ")) + ". Tiene \(total) enlaces."

        case "archive_page":
            let restore = a["restore"] as? Bool ?? false
            let archiveId = try page("id")
            try checkUnlocked(archiveId)
            let p = try store.update(archiveId) { $0.meta.archived = !restore }
            return "\(restore ? "Restaurada" : "Archivada"): \(label(p.meta))"

        case "create_database":
            var schema: [PropDef] = []
            let given = a["properties"] as? [[String: Any]] ?? []
            let props: [[String: Any]] = given.isEmpty
                ? [["name": "Nombre", "type": "title"], ["name": "Estado", "type": "select", "options": ["Pendiente", "En curso", "Hecho"]]]
                : given
            if !props.contains(where: { $0["type"] as? String == "title" }) { schema.append(PropDef(id: "nombre", name: "Nombre", type: .title)) }
            for p in props {
                let pname = p["name"] as? String ?? "Campo"
                guard let type = PropType(rawValue: p["type"] as? String ?? "") else { throw StoreError("Tipo no válido en «\(pname)».") }
                var def = PropDef(id: uniquePropId(schema, pname), name: pname, type: type)
                let opts = Self.options(p["options"])
                if !opts.isEmpty { def.options = opts }
                else if type == .select || type == .multiSelect { def.options = [] }
                schema.append(def)
            }
            let db = try store.create(title: a["title"] as? String ?? "", parent: try optPage("parent"), database: true, icon: try iconImage() ?? str("icon"), schema: schema)
            return "Creada base de datos: \(label(db.meta)) [\(db.meta.id)]\nPropiedades: \(schemaLine(db.meta))"

        case "set_options":
            let id = try page("database")
            try checkUnlocked(id)
            let wanted = try need("property").lowercased()
            let fresh = Self.options(a["options"])
            guard !fresh.isEmpty else { throw StoreError("Faltan las opciones: una lista de {name, color}.") }
            var done = ""
            let db = try store.update(id) { page in
                guard var schema = page.meta.schema,
                      let i = schema.firstIndex(where: { ($0.name.lowercased() == wanted || $0.id == wanted) && ($0.type == .select || $0.type == .multiSelect) }) else { return }
                var list = schema[i].options ?? []
                for option in fresh {
                    if let j = list.firstIndex(where: { $0.name.lowercased() == option.name.lowercased() }) { list[j].color = option.color }
                    else { list.append(option) }
                }
                schema[i].options = list
                page.meta.schema = schema
                done = schema[i].name
            }
            guard !done.isEmpty else { throw StoreError("«\(try need("property"))» no es una propiedad select o multi_select de esa base de datos. Las que hay: \(schemaLine(db.meta))") }
            return "Opciones de «\(done)» guardadas en \(label(db.meta))."

        case "query_database":
            let id = try page("id")
            let db = try store.get(id)
            guard db.meta.isDatabase else { throw StoreError("«\(db.meta.displayTitle)» es una página normal, no una base de datos. Léela con read_page.") }
            let schema = db.meta.schema ?? []
            var rows = store.children(of: id)
            for (key, val) in a["where"] as? [String: Any] ?? [:] {
                guard let def = findProp(schema, key) else { throw StoreError("No existe la propiedad «\(key)». Propiedades: \(schemaLine(db.meta))") }
                let q = norm("\(val)")
                rows = rows.filter { norm(def.type == .title ? $0.title : $0.props?[def.id]?.display ?? "").contains(q) }
            }
            if let text = str("text") {
                let q = norm(text)
                rows = rows.filter { r in
                    let body = (try? store.get(r.id).content) ?? ""
                    return norm(r.title + " " + (r.props?.values.map(\.display).joined(separator: " ") ?? "") + " " + body).contains(q)
                }
            }
            let lim = max(1, min(500, int("limit", 50)))
            let saved = DbRules.describe(db.meta.view, schema: schema).map { $0 + "\n" } ?? ""
            var out = "\(label(db.meta)) [\(id)] · \(rows.count) filas\n" + saved + "\n" + (rows.isEmpty ? "(sin filas)" : table(db.meta, rows, limit: lim))
            if a["include_content"] as? Bool == true {
                for r in rows.prefix(lim) {
                    let c = ((try? store.get(r.id).content) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !c.isEmpty { out += "\n\n## \(r.displayTitle) [\(r.id)]\n\(c)" }
                }
            }
            return out

        case "upsert_row":
            let dbId = try page("database")
            let db = try store.get(dbId)
            guard db.meta.isDatabase else { throw StoreError("«\(db.meta.displayTitle)» es una página normal, no una base de datos. Para escribir en ella usa update_page.") }
            var schema = db.meta.schema ?? []
            let row = try optPage("row_id").map { try store.get($0) }
            if let row, row.meta.parent != dbId { throw StoreError("Esa fila no pertenece a esa base de datos.") }
            var props = row?.meta.props ?? [:]
            var title = row?.meta.title ?? ""
            var unknown: [String] = []
            var warnings: [String] = []
            for (key, raw) in a["values"] as? [String: Any] ?? [:] {
                guard let def = findProp(schema, key) else { unknown.append(key); continue }
                if def.type == .title { title = (raw as? String) ?? "\(raw)"; continue }
                // Lo que no encaja con el tipo no se guarda a medias ni en silencio: se dice.
                let text = ((raw as? String) ?? (raw is NSNull ? "" : "\(raw)")).trimmingCharacters(in: .whitespaces)
                if def.type == .number, !(raw is NSNumber), !text.isEmpty, Double(text.replacingOccurrences(of: ",", with: ".")) == nil {
                    throw StoreError("«\(def.name)» es un número y «\(text)» no lo es. Escribe solo la cifra, por ejemplo 12.5.")
                }
                if def.type == .date, !text.isEmpty {
                    guard text.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil else {
                        throw StoreError("«\(def.name)» es una fecha y «\(text)» no tiene la forma AAAA-MM-DD. " + AgentDate.today())
                    }
                    if text.count > 10 { warnings.append("«\(def.name)» guarda solo el día: la hora de «\(text)» no se ha guardado") }
                }
                props[def.id] = coerce(def, raw)
            }
            if !unknown.isEmpty { throw StoreError("Propiedades desconocidas: \(unknown.joined(separator: ", ")). Existen: \(schemaLine(db.meta))") }
            if ensureOptions(&schema, props) { try store.update(dbId) { $0.meta.schema = schema } }
            let content = a["content"] as? String
            let saved: Page
            if let row {
                saved = try store.update(row.meta.id) { p in
                    p.meta.title = title; p.meta.props = props
                    if let content { p.content = content }
                }
            } else {
                saved = try store.create(title: title, parent: dbId, content: content ?? "", props: props)
            }
            return "\(row == nil ? "Fila creada" : "Fila actualizada"): \(saved.meta.displayTitle) [\(saved.meta.id)]"
                + (warnings.isEmpty ? "" : "\nAVISO: " + warnings.joined(separator: "; ") + ".")

        case "about":
            return AgentDate.today() + "\n\n" + MCPServer.guide

        // Calendario, notas rápidas y enlaces los atiende la app abierta (ver AgentBridge).
        case "calendar_list":
            return AgentDate.today() + "\n" + (try AgentBridge.ask(root: store.root, op: "calendars", args: a, queueable: false))
        case "calendar_events":
            return AgentDate.today() + "\n" + (try AgentBridge.ask(root: store.root, op: "events", args: a, queueable: false))
        case "calendar_save_event":
            return try AgentBridge.ask(root: store.root, op: "event_save", args: a, queueable: str("id") == nil)
        case "calendar_delete_event":
            return try AgentBridge.ask(root: store.root, op: "event_delete", args: ["id": try need("id"), "series": (a["series"] as? Bool) ?? false], queueable: false)
        case "notes_list":
            return try AgentBridge.ask(root: store.root, op: "notes", args: a, queueable: false)
        case "notes_add":
            return try AgentBridge.ask(root: store.root, op: "note_add", args: ["text": try need("text"), "color": str("color") ?? ""], queueable: true)
        case "notes_delete":
            return try AgentBridge.ask(root: store.root, op: "note_delete", args: ["id": try need("id")], queueable: false)
        case "notes_update":
            var args: [String: Any] = ["id": try need("id"), "color": str("color") ?? ""]
            if let text = a["text"] as? String { args["text"] = text }
            return try AgentBridge.ask(root: store.root, op: "note_update", args: args, queueable: false)
        case "press_sources":
            return try AgentBridge.ask(root: store.root, op: "news_sources", args: [:], queueable: false)
        case "press_news":
            return try AgentBridge.ask(root: store.root, op: "news", args: a, queueable: false)
        case "press_add":
            var args: [String: Any] = ["url": try need("url")]
            if let group = str("group") { args["group"] = group }
            return try AgentBridge.ask(root: store.root, op: "news_add", args: args, queueable: false)
        case "press_group":
            var args: [String: Any] = ["group": a["group"] as? String ?? ""]
            if let names = a["names"] as? [String] { args["names"] = names } else if let one = a["names"] as? String { args["names"] = [one] }
            return try AgentBridge.ask(root: store.root, op: "news_group", args: args, queueable: false)
        case "press_remove":
            return try AgentBridge.ask(root: store.root, op: "news_remove", args: ["name": try need("name")], queueable: false)
        case "links_remove":
            return try AgentBridge.ask(root: store.root, op: "link_remove", args: ["url": try need("url")], queueable: false)
        case "invest_list":
            return try AgentBridge.ask(root: store.root, op: "invest_list", args: [:], queueable: false)
        case "invest_search":
            return try AgentBridge.ask(root: store.root, op: "invest_search", args: ["query": try need("query")], queueable: false)
        case "invest_add":
            var args: [String: Any] = ["query": try need("query")]
            if let portfolio = str("portfolio") { args["portfolio"] = portfolio }
            return try AgentBridge.ask(root: store.root, op: "invest_add", args: args, queueable: false)
        case "invest_remove":
            var args: [String: Any] = ["symbol": try need("symbol")]
            if let portfolio = str("portfolio") { args["portfolio"] = portfolio }
            return try AgentBridge.ask(root: store.root, op: "invest_remove", args: args, queueable: false)
        case "add_image":
            let id = try page("id")
            try checkUnlocked(id)
            // La app guarda la imagen con los datos y devuelve dónde ha quedado; aquí se apunta en la página.
            let saved = try AgentBridge.ask(root: store.root, op: "attach", args: ["path": try need("path")], queueable: false)
            let width = int("width", 0)
            let line = "![" + (width >= 16 ? "|\(width)" : "") + "](" + saved + ")"
            let p = try store.update(id) { page in
                page.content = (page.content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + line).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return "Imagen añadida al final de \(label(p.meta)) [\(id)]."
        case "links_list":
            return try AgentBridge.ask(root: store.root, op: "links", args: a, queueable: false)
        case "links_add":
            return try AgentBridge.ask(root: store.root, op: "link_add", args: a["group"] is String ? ["url": try need("url"), "title": str("title") ?? "", "group": a["group"] as? String ?? ""] : ["url": try need("url"), "title": str("title") ?? ""], queueable: true)

        default:
            throw StoreError("No existe la herramienta «\(name)». Las que hay: " + Tools.definitions.compactMap { $0["name"] as? String }.joined(separator: ", "))
        }
    }
}
