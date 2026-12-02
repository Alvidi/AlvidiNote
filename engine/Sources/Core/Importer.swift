// Importa las páginas del AlviNote antiguo (Guardados/Paginas/<UUID>/Pagina.json + Texto.rtf).
import AppKit

enum OldAlviNoteImporter {
    static func looksLikeOldFolder(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("Paginas").path)
    }

    private static func rtfText(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url),
              let attr = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        else { return "" }
        return attr.string.components(separatedBy: "\n").map { line -> String in
            var l = line
            for bullet in ["•\t", "• ", "◦ ", "▪ "] where l.trimmingCharacters(in: .whitespaces).hasPrefix(bullet.trimmingCharacters(in: .whitespaces)) {
                l = "- " + l.trimmingCharacters(in: .whitespaces).dropFirst(1).trimmingCharacters(in: .whitespaces)
                break
            }
            return l
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Devuelve cuántas páginas se importaron.
    @discardableResult
    static func run(from folder: URL, into store: Store) throws -> Int {
        let pagesDir = folder.appendingPathComponent("Paginas")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: pagesDir, includingPropertiesForKeys: nil)) ?? []
        var old: [[String: Any]] = []
        for d in dirs {
            guard let data = try? Data(contentsOf: d.appendingPathComponent("Pagina.json")),
                  var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            obj["_text"] = rtfText(d.appendingPathComponent("Texto.rtf"))
            old.append(obj)
        }
        old.sort { ($0["modified"] as? Double ?? 0) < ($1["modified"] as? Double ?? 0) }
        var ids: [String: String] = [:]
        var done = Set<String>()
        var count = 0

        func create(_ o: [String: Any]) throws {
            guard let oid = o["id"] as? String, !done.contains(oid) else { return }
            if let p = o["parentID"] as? String, !done.contains(p), let parentObj = old.first(where: { $0["id"] as? String == p }) {
                try create(parentObj)
            }
            done.insert(oid)
            let parent = (o["parentID"] as? String).flatMap { ids[$0] }
            let title = o["title"] as? String ?? ""
            let text = o["_text"] as? String ?? ""
            let kind = o["kind"] as? String
            let table = o["table"] as? [String: Any]
            let columns = table?["columns"] as? [[String: Any]] ?? []
            let rows = table?["rows"] as? [[String: Any]] ?? []
            let page: Page
            if kind == "database", table != nil {
                var schema: [PropDef] = []
                var colMap: [String: Int] = [:]
                for (i, c) in columns.enumerated() {
                    let isStatus = c["isStatus"] as? Bool ?? false
                    let name = (c["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Campo \(i + 1)"
                    schema.append(PropDef(id: "p\(i + 1)", name: name, type: i == 0 ? .title : isStatus ? .select : .text, options: isStatus ? [] : nil))
                    if let cid = c["id"] as? String { colMap[cid] = i }
                }
                page = try store.create(title: title, parent: parent, database: true, content: text, schema: schema)
                for r in rows {
                    var props: [String: PropValue] = [:]
                    var rowTitle = ""
                    for (cid, val) in r["values"] as? [String: String] ?? [:] where !val.isEmpty {
                        guard let i = colMap[cid] else { continue }
                        if schema[i].type == .title { rowTitle = val } else { props[schema[i].id] = .text(val) }
                    }
                    ensureOptions(&schema, props)
                    if !rowTitle.isEmpty || !props.isEmpty { try store.create(title: rowTitle, parent: page.meta.id, props: props) }
                }
                try store.update(page.meta.id) { $0.meta.schema = schema }
            } else if kind == "grid", table != nil {
                let filled = rows.filter { ($0["values"] as? [String: String] ?? [:]).values.contains { !$0.isEmpty } }
                var md = ""
                if !filled.isEmpty {
                    let names = columns.map { $0["name"] as? String ?? "" }
                    md = "| " + names.joined(separator: " | ") + " |\n|" + names.map { _ in "---" }.joined(separator: "|") + "|\n"
                    for r in filled {
                        let vals = r["values"] as? [String: String] ?? [:]
                        md += "| " + columns.map { (vals[$0["id"] as? String ?? ""] ?? "").replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |\n"
                    }
                }
                page = try store.create(title: title, parent: parent, content: [text, md].filter { !$0.isEmpty }.joined(separator: "\n\n"))
            } else {
                page = try store.create(title: title, parent: parent, content: text)
            }
            ids[oid] = page.meta.id
            count += 1
        }
        for o in old { try create(o) }
        return count
    }
}
