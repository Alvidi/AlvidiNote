import AppKit

// MARK: - Colores para el código, según el lenguaje

/// Pinta un bloque de código por encima: palabras clave, textos, números, comentarios y llamadas.
/// No pretende ser un compilador: lo justo para que se lea mejor, como en un editor de código.
enum CodeHighlighter {
    struct Language {
        let name: String
        var keywords: Set<String> = []
        var lineComments: [String] = []
        var blockComment: (String, String)? = nil
        var strings: [String] = ["\"", "'"]
        /// Las palabras que empiezan por mayúscula son tipos (Swift, Java…).
        var capitalTypes = false
        var caseInsensitive = false
    }

    private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }

    private static let cLike = "if else for while do switch case default break continue return void int long short char float double bool true false null new class struct enum static const public private protected this try catch finally throw import using namespace typedef sizeof unsigned signed auto virtual override interface extends implements package final abstract var let function async await"

    /// Los lenguajes que se saben pintar, por el nombre que lleva el bloque (en minúsculas).
    static let languages: [String: Language] = {
        var all: [String: Language] = [:]
        func add(_ keys: [String], _ language: Language) { for key in keys { all[key] = language } }
        add(["python", "py"], Language(name: "Python", keywords: words("def class return if elif else for while in not and or is None True False import from as with try except finally raise pass break continue lambda yield global nonlocal assert del async await self print"), lineComments: ["#"], strings: ["\"\"\"", "'''", "\"", "'"]))
        add(["javascript", "js", "typescript", "ts", "jsx", "tsx"], Language(name: "JavaScript", keywords: words("function return if else for while do switch case default break continue var let const new class extends super this typeof instanceof in of try catch finally throw async await import export from as null undefined true false void delete yield static get set interface type enum implements public private protected readonly"), lineComments: ["//"], blockComment: ("/*", "*/"), strings: ["`", "\"", "'"], capitalTypes: true))
        add(["swift"], Language(name: "Swift", keywords: words("func let var if else guard for while repeat switch case default break continue return in where struct class enum protocol extension import init deinit self Self super nil true false try catch throw throws rethrows do defer as is static final private fileprivate internal public open override mutating lazy weak unowned some any async await actor typealias associatedtype inout"), lineComments: ["//"], blockComment: ("/*", "*/"), strings: ["\"\"\"", "\""], capitalTypes: true))
        add(["bash", "sh", "shell", "zsh"], Language(name: "Bash", keywords: words("if then else elif fi for in do done while until case esac function return exit export local readonly echo cd ls rm cp mv mkdir sudo source set unset true false"), lineComments: ["#"]))
        add(["c", "c++", "cpp", "c#", "csharp", "java", "kotlin", "go", "rust", "php", "objective-c"], Language(name: "C", keywords: words(cLike + " fn impl trait pub mut use mod match loop where func defer go chan map range fun val when object companion data echo foreach elseif nullptr template typename string"), lineComments: ["//"], blockComment: ("/*", "*/"), capitalTypes: true))
        add(["ruby", "rb"], Language(name: "Ruby", keywords: words("def end class module if elsif else unless while until for in do return yield begin rescue ensure raise require include attr_accessor nil true false self puts and or not then case when"), lineComments: ["#"]))
        add(["lua"], Language(name: "Lua", keywords: words("local function end if then else elseif for while do repeat until return break nil true false and or not in"), lineComments: ["--"]))
        add(["sql"], Language(name: "SQL", keywords: words("select from where and or not insert into values update set delete create table drop alter add column join left right inner outer on group by order having limit offset as distinct null is in like between union all primary key foreign references index view begin commit rollback case when then else end count sum avg min max"), lineComments: ["--"], blockComment: ("/*", "*/"), strings: ["'", "\""], caseInsensitive: true))
        add(["json"], Language(name: "JSON", keywords: words("true false null"), strings: ["\""]))
        add(["yaml", "yml"], Language(name: "YAML", keywords: words("true false null yes no on off"), lineComments: ["#"]))
        add(["css", "scss"], Language(name: "CSS", keywords: words("important media import from to and not only"), blockComment: ("/*", "*/")))
        add(["html", "xml", "svg"], Language(name: "HTML", blockComment: ("<!--", "-->")))
        add(["markdown", "md"], Language(name: "Markdown"))
        // Scripts de Nuke (.nk): cada nodo es «Clase { … }» con una propiedad por línea.
        add(["nuke", "tcl", "nk"], Language(name: "Nuke", keywords: words("set push version end_group clone inputs name xpos ypos selected addUserKnob"), lineComments: ["#"], strings: ["\""], capitalTypes: true))
        return all
    }()

    /// Adivina el lenguaje de un bloque que no lo dice. Nulo: no está claro, se deja como texto.
    static func detect(_ text: String) -> String? {
        let sample = String(text.prefix(6000))
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return nil }
        func has(_ pattern: String) -> Bool { sample.range(of: pattern, options: [.regularExpression]) != nil }
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]))?.numberOfMatches(in: sample, range: NSRange(location: 0, length: (sample as NSString).length)) ?? 0
        }
        if has("addUserKnob|cut_paste_input|end_group") || (count("^\\s*(xpos|ypos) -?\\d+") >= 2 && count("^\\s*name \\w+") >= 1) { return "nuke" }
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")), text.count < 400_000, let data = text.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil { return "json" }
        if trimmed.hasPrefix("<") && has("</[A-Za-z][^>]*>|/>") { return trimmed.lowercased().hasPrefix("<?xml") ? "xml" : "html" }
        if trimmed.hasPrefix("#!") && has("^#!.*\\b(ba|z)?sh\\b") { return "bash" }
        var scores: [String: Int] = [:]
        scores["python"] = count("^\\s*(def|class) \\w+.*:\\s*$") * 3 + count("^\\s*(import \\w+|from [\\w.]+ import )") * 2 + count("^\\s*(elif |except|print\\()") * 2 + count("\\bself\\.") + count("^\\s*(if|for|while) .*:\\s*$")
        scores["swift"] = count("\\bfunc \\w+\\(") * 3 + count("^\\s*(let|var) \\w+\\s*(:|=)") + count("\\bguard let\\b|\\bimport (SwiftUI|Foundation|AppKit|UIKit)\\b|@State\\b") * 3 + count("->")
        scores["javascript"] = count("\\bfunction\\b|=>") * 2 + count("^\\s*(const|let|var) \\w+\\s*=") * 2 + count("console\\.log|document\\.|require\\(|\\bexport (default|const|function)\\b") * 3
        scores["sql"] = count("(?i)^\\s*(select .* from|insert into|update \\w+ set|create table|delete from)\\b") * 4
        scores["css"] = count("^\\s*[.#]?[\\w-]+(\\s*[,>]\\s*[.#]?[\\w-]+)*\\s*\\{\\s*$") * 2 + count("^\\s*[a-z-]+\\s*:\\s*[^;{]+;\\s*$")
        scores["bash"] = count("^\\s*(\\$ |sudo |cd |ls |echo |git |npm |brew |pip3? |curl |chmod |mkdir |export \\w+=)") * 2
        scores["c"] = count("^\\s*#include\\b|\\b(int|void) main\\(|\\bpublic (static |class )|\\bfn \\w+\\(|\\bfunc \\w+\\(.*\\) .*\\{") * 3 + count(";\\s*$")
        if scores["css", default: 0] < 4 { scores["css"] = 0 }
        if scores["c", default: 0] < 6 { scores["c"] = 0 }
        guard let best = scores.max(by: { $0.value < $1.value }), best.value >= 3 else { return nil }
        return best.key
    }

    // Colores del sistema: se adaptan solos al modo claro y al oscuro.
    private static let keywordColor = NSColor.systemPink
    private static let stringColor = NSColor.systemOrange
    private static let numberColor = NSColor.systemYellow
    private static let commentColor = NSColor.secondaryLabelColor
    private static let typeColor = NSColor.systemTeal
    private static let callColor = NSColor.systemBlue
    private static let keyColor = NSColor.systemPurple

    private static var compiled: [String: NSRegularExpression] = [:]

    private static func regex(for key: String, _ language: Language) -> NSRegularExpression? {
        if let hit = compiled[key] { return hit }
        func esc(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }
        var parts: [String] = []
        var comments: [String] = []
        if let block = language.blockComment { comments.append(esc(block.0) + "[\\s\\S]*?(?:" + esc(block.1) + "|\\z)") }
        for mark in language.lineComments { comments.append(esc(mark) + (mark == "#" ? "(?![0-9a-fA-F]{3,8}\\b)" : "") + "[^\\n]*") }
        parts.append("(" + (comments.isEmpty ? "(?!)" : comments.joined(separator: "|")) + ")")
        var strings: [String] = []
        for quote in language.strings {
            let q = esc(quote)
            strings.append(quote.count == 3 ? q + "[\\s\\S]*?(?:" + q + "|\\z)" : q + "(?:\\\\.|[^\\\\\\n" + q + "])*" + (quote == "`" ? "(?:`|\\z)" : "(?:" + q + "|$)"))
        }
        parts.append("(" + (strings.isEmpty ? "(?!)" : strings.joined(separator: "|")) + ")")
        parts.append("(\\b(?:0[xX][0-9a-fA-F]+|\\d[\\d_]*(?:\\.\\d+)?(?:[eE][+-]?\\d+)?)\\b)")
        parts.append("([A-Za-z_@$][A-Za-z0-9_]*)")
        let made = try? NSRegularExpression(pattern: parts.joined(separator: "|"), options: [.anchorsMatchLines])
        compiled[key] = made
        return made
    }

    private static let tag = try! NSRegularExpression(pattern: "</?[A-Za-z][A-Za-z0-9:-]*|/?>")
    private static let attribute = try! NSRegularExpression(pattern: "\\b[A-Za-z_:][A-Za-z0-9_:.-]*(?==)")

    /// Deja el texto con su letra de código y, si se conoce el lenguaje, con sus colores.
    static func apply(to storage: NSTextStorage, lang: String) {
        let text = storage.string
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes([.font: CodeTextView.codeFont, .foregroundColor: NSColor.labelColor], range: full)
        let clean = lang.trimmingCharacters(in: .whitespaces).lowercased()
        let key = clean.isEmpty ? (detect(text) ?? "") : clean
        guard ns.length <= 400_000, let language = languages[key], let regex = regex(for: key, language) else { return }
        func paint(_ color: NSColor, _ range: NSRange) { storage.addAttribute(.foregroundColor, value: color, range: range) }

        if language.name == "HTML" {
            for m in tag.matches(in: text, range: full) { paint(keywordColor, m.range) }
            for m in attribute.matches(in: text, range: full) { paint(typeColor, m.range) }
        }
        let isNuke = language.name == "Nuke", isJSON = language.name == "JSON", isCSS = language.name == "CSS", isYAML = language.name == "YAML"
        for m in regex.matches(in: text, range: full) {
            if m.range(at: 1).location != NSNotFound { paint(commentColor, m.range(at: 1)); continue }
            if m.range(at: 2).location != NSNotFound {
                let r = m.range(at: 2)
                // En JSON, el texto que va antes de «:» es el nombre del campo.
                var isKey = false
                if isJSON {
                    var i = NSMaxRange(r)
                    while i < ns.length, ns.character(at: i) == 32 { i += 1 }
                    isKey = i < ns.length && ns.character(at: i) == 58
                }
                paint(isKey ? keyColor : stringColor, r)
                continue
            }
            if m.range(at: 3).location != NSNotFound { paint(numberColor, m.range(at: 3)); continue }
            let r = m.range(at: 4)
            guard r.location != NSNotFound, language.name != "HTML", language.name != "Markdown" else { continue }
            let word = ns.substring(with: r)
            let next: unichar = NSMaxRange(r) < ns.length ? ns.character(at: NSMaxRange(r)) : 0
            // ¿Es la primera palabra de su línea?
            var start = r.location
            while start > 0, ns.character(at: start - 1) == 32 || ns.character(at: start - 1) == 9 { start -= 1 }
            let first = start == 0 || ns.character(at: start - 1) == 10
            if isNuke {
                if first, next == 32, NSMaxRange(r) + 1 < ns.length, ns.character(at: NSMaxRange(r) + 1) == 123 { paint(typeColor, r) }   // «Blur {»
                else if language.keywords.contains(word) { paint(keywordColor, r) }
                else if first { paint(keyColor, r) }                                                                            // nombre de la propiedad
                continue
            }
            if (isCSS || isYAML), next == 58, first { paint(keyColor, r); continue }
            if language.keywords.contains(language.caseInsensitive ? word.lowercased() : word) { paint(keywordColor, r) }
            else if next == 40 { paint(callColor, r) }
            else if language.capitalTypes, let c = word.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(c), word.count > 1 { paint(typeColor, r) }
        }
    }

    /// El nombre para enseñar del lenguaje adivinado («Python»), o nulo.
    static func detectedName(_ text: String) -> String? { detect(text).flatMap { languages[$0]?.name } }
}
