#!/usr/bin/env python3
"""Pasa una exportación de Notion (formato HTML, con subpáginas) a una carpeta de datos de AlvidiNote.

Uso:  python3 importar_notion.py <carpeta de la exportación descomprimida> <carpeta data> [--probar] [--dentro=<id de página>]

Con --dentro, lo importado cuelga de esa página (y se enlaza al final de ella) en vez de ir a la raíz.

Cada página de Notion acaba como un archivo en data/paginas; las imágenes, iconos y PDFs van a data/adjuntos.
No toca las páginas que ya hubiera: las de Notion llevan su propio identificador, así que repetir la
importación las vuelve a escribir sin duplicarlas.
"""
import hashlib
import json
import os
import re
import shutil
import sys
import unicodedata
from datetime import datetime, timezone
from html.parser import HTMLParser
from urllib.parse import unquote

VOID = {"img", "hr", "br", "input", "col", "meta", "link", "wbr"}
FENCE = "`" * 3
COLORS = {"gray", "brown", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "red"}


class Node:
    def __init__(self, tag, attrs=None, parent=None):
        self.tag = tag
        self.attrs = dict(attrs or [])
        self.children = []
        self.parent = parent

    @property
    def classes(self):
        return (self.attrs.get("class") or "").split()

    def has(self, cls):
        return cls in self.classes

    def elements(self):
        return [c for c in self.children if isinstance(c, Node)]

    def walk(self):
        for c in self.children:
            if isinstance(c, Node):
                yield c
                yield from c.walk()

    def find(self, tag=None, cls=None):
        for n in self.walk():
            if (tag is None or n.tag == tag) and (cls is None or n.has(cls)):
                return n
        return None

    def findall(self, tag=None, cls=None):
        return [n for n in self.walk() if (tag is None or n.tag == tag) and (cls is None or n.has(cls))]

    def text(self):
        out = []
        for c in self.children:
            out.append(c if isinstance(c, str) else ("\n" if c.tag == "br" else c.text()))
        return "".join(out)


class Tree(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("root")
        self.cur = self.root

    def handle_starttag(self, tag, attrs):
        node = Node(tag, attrs, self.cur)
        self.cur.children.append(node)
        if tag not in VOID:
            self.cur = node

    def handle_startendtag(self, tag, attrs):
        self.cur.children.append(Node(tag, attrs, self.cur))

    def handle_endtag(self, tag):
        n = self.cur
        while n is not None and n.tag != tag:
            n = n.parent
        if n is not None and n.parent is not None:
            self.cur = n.parent

    def handle_data(self, data):
        self.cur.children.append(data)


def parse(path):
    t = Tree()
    with open(path, encoding="utf-8", errors="replace") as f:
        t.feed(f.read())
    return t.root


def hexid(value):
    return re.sub(r"[^0-9a-f]", "", (value or "").lower())


def color_of(node):
    for c in node.classes:
        m = re.match(r"block-color-([a-z]+)(?:_background)?$", c)
        if m and m.group(1) in COLORS:
            return m.group(1)
    return None


def background_of(node):
    """Color de fondo de un bloque de texto (no el color de la letra)."""
    for c in node.classes:
        m = re.match(r"block-color-([a-z]+)_background$", c)
        if m and m.group(1) in COLORS:
            return m.group(1)
    return None


def slug(name, used):
    base = unicodedata.normalize("NFD", name.lower())
    base = "".join(ch for ch in base if unicodedata.category(ch) != "Mn")
    base = re.sub(r"[^a-z0-9]+", "_", base).strip("_") or "campo"
    out, n = base, 2
    while out in used:
        out = f"{base}_{n}"
        n += 1
    used.add(out)
    return out


class Importer:
    def __init__(self, source, data):
        self.source = os.path.abspath(source)
        self.data = os.path.abspath(data)
        self.pages_dir = os.path.join(self.data, "paginas")
        self.files_dir = os.path.join(self.data, "adjuntos")
        self.now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        self.files = {}      # id de página -> ruta del html
        self.folder = {}     # ruta de carpeta -> id de la página a la que pertenece
        self.pages = {}      # id -> {"meta":…, "content":…}
        self.attached = {}   # ruta de origen -> nombre en adjuntos
        self.used_names = set(os.listdir(self.files_dir)) if os.path.isdir(self.files_dir) else set()
        self.notes = []

    # ---- Preparación

    def scan(self):
        for base, _, names in os.walk(self.source):
            for name in names:
                m = re.match(r"^(.*?)\s*([0-9a-f]{32})\.html$", name)
                if m:
                    path = os.path.join(base, name)
                    self.files[m.group(2)] = path
                    self.folder[self.own_folder(path, m.group(2))] = m.group(2)

    @staticmethod
    def own_folder(path, pid):
        """La carpeta donde Notion guarda las subpáginas de esa página.

        Normalmente se llama como la página; si hay dos páginas con el mismo nombre,
        Notion le añade un trozo del identificador ("ORDEN (1) 3740-5e69")."""
        plain = path[: -len(".html") - 33].rstrip()
        tagged = f"{plain} {pid[:4]}-{pid[-4:]}"
        return tagged if os.path.isdir(tagged) else plain

    def attach(self, src, page_path):
        """Copia un archivo de la exportación a adjuntos y devuelve su nombre allí."""
        if not src or re.match(r"^[a-z]+:", src):
            return None
        path = os.path.normpath(os.path.join(os.path.dirname(page_path), unquote(src)))
        if not os.path.isfile(path):
            return None
        if path in self.attached:
            return self.attached[path]
        base = re.sub(r"[^A-Za-z0-9._-]+", "_", os.path.basename(path)).strip("_") or "archivo"
        name = base
        if name in self.used_names:
            digest = hashlib.md5(path.encode()).hexdigest()[:6]
            stem, ext = os.path.splitext(base)
            name = f"{stem}-{digest}{ext}"
        self.used_names.add(name)
        self.attached[path] = name
        os.makedirs(self.files_dir, exist_ok=True)
        shutil.copyfile(path, os.path.join(self.files_dir, name))
        return name

    # ---- Texto dentro de una línea

    def inline(self, node, page_path):
        out = []
        for c in node.children:
            if isinstance(c, str):
                out.append(c)
                continue
            if c.tag == "br":
                out.append("\n")
                continue
            if c.tag in ("ul", "ol", "table", "figure", "details", "div") and c.tag != "div":
                continue
            inner = self.inline(c, page_path)
            if c.tag in ("strong", "b"):
                out.append(self.wrap(inner, "**"))
            elif c.tag in ("em", "i"):
                out.append(self.wrap(inner, "*"))
            elif c.tag in ("del", "s"):
                out.append(self.wrap(inner, "~~"))
            elif c.tag == "code":
                out.append("`" + inner.replace("`", "'") + "`" if inner.strip() else inner)
            elif c.tag == "a":
                href = c.attrs.get("href", "")
                if c.attrs.get("data-notion-page-id") or href.endswith(".html") or not href:
                    out.append(inner)
                elif re.match(r"^(https?:|mailto:)", href):
                    label = inner.strip() or href
                    out.append(label if label == href else f"[{label}]({href})")
                else:
                    name = self.attach(href, page_path)
                    out.append(f"[{inner.strip() or name}](../adjuntos/{name})" if name else inner)
            elif c.tag == "mark":
                # Texto resaltado de Notion: color de letra o de fondo.
                m = next((re.match(r"highlight-([a-z]+)(_background)?$", x) for x in c.classes if x.startswith("highlight-")), None)
                if m and m.group(1) in COLORS and inner.strip() and "\n" not in inner and "}}" not in inner:
                    lead = inner[: len(inner) - len(inner.lstrip())]
                    trail = inner[len(inner.rstrip()):]
                    out.append(lead + "{{" + m.group(1) + ("_bg" if m.group(2) else "") + "|" + inner.strip() + "}}" + trail)
                else:
                    out.append(inner)
            elif c.tag == "img":
                continue
            else:
                out.append(inner)
        return "".join(out)

    @staticmethod
    def wrap(text, mark):
        """Pone **negrita** (o cursiva) dejando fuera los espacios de los extremos."""
        if not text.strip():
            return text
        lead = text[: len(text) - len(text.lstrip())]
        trail = text[len(text.rstrip()):]
        core = text.strip()
        if core.startswith(mark) and core.endswith(mark) and len(core) > 2 * len(mark):
            return text
        return f"{lead}{mark}{core}{mark}{trail}"

    @staticmethod
    def raw_text(node):
        # El texto tal cual, devolviendo los asteriscos que Notion se comió al pegarlo (los tomó por cursiva).
        out = []
        for c in node.children:
            if isinstance(c, str):
                out.append(c)
            elif c.tag == "br":
                out.append("\n")
            elif c.tag in ("em", "i"):
                out.append("*" + Importer.raw_text(c) + "*")
            elif c.tag in ("strong", "b"):
                out.append("**" + Importer.raw_text(c) + "**")
            else:
                out.append(Importer.raw_text(c))
        return "".join(out)

    def pasted_code(self, node):
        # Un párrafo largo, línea a línea, con pinta de script (llaves, sin frases): va como bloque de código,
        # que es como se lee y se copia bien. Devuelve None si es texto normal.
        text = self.raw_text(node).strip("\n")
        lines = text.split("\n")
        if len(lines) < 8:
            return None
        marks = sum(1 for l in lines if re.search(r"[{}\[\]$=;]", l))
        average = sum(len(l) for l in lines) / len(lines)
        if marks >= len(lines) * 0.2 and average < 70:
            return text.replace(FENCE, "` ` `")
        return None

    def line(self, node, page_path):
        return re.sub(r"[ \t]+\n", "\n", self.inline(node, page_path)).strip()

    # ---- Bloques

    def blocks(self, node, page, indent=0):
        """Convierte los hijos de `node` en una lista de (tipo, texto Markdown)."""
        out = []
        path = page["path"]
        pad = " " * indent
        for c in node.children:
            if isinstance(c, str):
                if c.strip():
                    out.append(("p", pad + c.strip()))
                continue
            tag = c.tag
            if tag == "p":
                text = self.line(c, path)
                if not text:
                    out.append(("blank", ""))  # un párrafo vacío de Notion: un hueco entre bloques
                    continue
                script = self.pasted_code(c)
                if script is not None:
                    out.append(("p", FENCE + "\n" + script + "\n" + FENCE))
                    continue
                if text:
                    color = background_of(c)
                    if color:  # una línea con color de fondo: «texto {color}»
                        text = "\n".join(l + " {" + color + "}" for l in text.split("\n"))
                    out.append(("p", text))
            elif tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
                text = self.line(c, path).replace("\n", " ")
                if text:
                    color = background_of(c)
                    out.append(("p", "#" * int(tag[1]) + " " + text + (" {" + color + "}" if color else "")))
            elif tag == "hr":
                out.append(("p", "---"))
            elif tag in ("ul", "ol"):
                out.extend(self.list_items(c, page, indent))
            elif tag == "figure":
                out.extend(self.figure(c, page))
            elif tag == "table" and c.has("simple-table"):
                out.append(("p", self.simple_table(c, path)))
            elif tag == "table" and c.has("collection-content"):
                out.append(("p", self.database(c, page, hexid(c.attrs.get("id")) or None, None)))
            elif tag == "div" and c.has("collection-content"):
                table = c.find("table", "collection-content")
                title = c.find(None, "collection-title")
                if table is not None:
                    own = hexid(c.attrs.get("id")) == page["id"]
                    name = None if own else (title.text().strip() if title is not None else "")
                    out.append(("p", self.database(table, page, hexid(c.attrs.get("id")), name)))
            elif tag == "div" and (c.has("column-list") or c.has("column")):
                out.extend(self.blocks(c, page, indent))
            elif tag == "aside":
                icon = c.find("span", "icon")
                emoji = (icon.attrs.get("data-emoji") + " ") if icon is not None and icon.attrs.get("data-emoji") else ""
                inner = [t for _, t in self.blocks(c, page)] or [self.line(c, path)]
                text = "\n".join(x for x in inner if x.strip())
                if text.strip():
                    lines = (emoji + text).split("\n")
                    out.append(("p", "\n".join("> " + l for l in lines if l.strip())))
            elif tag == "blockquote":
                text = self.line(c, path)
                if text:
                    out.append(("p", "\n".join("> " + l for l in text.split("\n") if l.strip())))
            elif tag == "pre":
                code = c.text().rstrip("\n")
                inner = c.find("code")
                lang = next((x[len("language-"):] for x in (inner.classes if inner is not None else []) if x.startswith("language-")), "")
                lang = "" if lang in ("plain", "plaintext", "plain-text", "text") else lang
                out.append(("p", FENCE + lang + "\n" + code.replace(FENCE, "` ` `") + "\n" + FENCE))
            elif tag == "nav":
                # El índice automático de Notion: queda como una lista con los mismos títulos y niveles.
                for item in c.findall("div", "table_of_contents-item"):
                    level = next((int(x.rsplit("-", 1)[1]) for x in item.classes if x.startswith("table_of_contents-indent-")), 0)
                    text = re.sub(r"\s+", " ", item.text()).strip()
                    if text:
                        out.append(("li", "  " * level + "- " + text))
            elif tag == "details":
                summary = c.find("summary")
                if summary is not None:
                    out.append(("p", "**" + self.line(summary, path) + "**"))
                rest = Node("div")
                rest.children = [x for x in c.children if x is not summary]
                out.extend(self.blocks(rest, page, indent))
            elif tag in ("div", "section", "span", "tbody"):
                if c.elements():
                    out.extend(self.blocks(c, page, indent))
                else:
                    text = self.line(c, path)
                    if text:
                        out.append(("p", text))
            else:
                text = self.line(c, path)
                if text:
                    out.append(("p", text))
        return out

    def list_items(self, lst, page, indent):
        out = []
        path = page["path"]
        start = int(lst.attrs.get("start") or 1) if lst.tag == "ol" else None
        for i, li in enumerate(x for x in lst.elements() if x.tag == "li"):
            details = next((x for x in li.elements() if x.tag == "details"), None)
            holder = li
            if details is not None:
                holder = Node("li")
                summary = details.find("summary")
                holder.children = list(summary.children) if summary is not None else []
            box = next((x for x in li.elements() if x.has("checkbox")), None)
            text = self.line(holder, path).replace("\n", " ")
            if box is not None:
                mark = "- [x] " if box.has("checkbox-on") else "- [ ] "
            elif start is not None:
                mark = f"{start + i}. "
            else:
                mark = "- "
            out.append(("li", " " * indent + mark + text))
            nested = Node("div")
            source = details if details is not None else li
            nested.children = [x for x in source.children if isinstance(x, Node) and x.tag in ("ul", "ol", "figure", "table", "pre", "blockquote", "div", "p") and not x.has("checkbox") and x.tag != "summary"]
            for kind, text in self.blocks(nested, page, indent + 2):
                out.append((kind if kind == "li" else "p", text if kind == "li" else " " * (indent + 2) + text.replace("\n", "\n" + " " * (indent + 2))))
        return out

    def figure(self, fig, page):
        path = page["path"]
        if fig.has("link-to-page"):
            a = fig.find("a")
            target = hexid(a.attrs.get("data-notion-page-id")) if a is not None else ""
            if target in self.files:
                page["links"].append(target)
                color = color_of(fig)
                return [("link", f"<!-- pagina:{target}{' ' + color if color else ''} -->")]
            text = a.text().strip() if a is not None else ""
            return [("p", "→ " + text)] if text else []
        img = fig.find("img")
        source = fig.find("div", "source")
        caption = fig.find("figcaption")
        out = []
        if fig.has("image") or (img is not None and source is None):
            src = fig.attrs.get("data-notion-image") or (img.attrs.get("src") if img is not None else "")
            name = self.attach(src, path)
            if name:
                # El ancho con el que se veía en Notion se conserva: «![|640](…)».
                m = re.search(r"width:\s*(\d+)(?:\.\d+)?px", img.attrs.get("style", "")) if img is not None else None
                out.append(("p", f"![{'|' + m.group(1) if m else ''}](../adjuntos/{name})"))
            elif src and re.match(r"^https?:", src):
                out.append(("p", f"![]({src})"))
        elif source is not None:
            a = source.find("a")
            if a is not None:
                href = a.attrs.get("href", "")
                label = (a.attrs.get("data-notion-file-alias") or a.text()).strip() or href
                name = self.attach(href, path)
                if name:
                    out.append(("p", f"📎 [{label}](../adjuntos/{name})"))
                elif href:
                    out.append(("p", label if label == href else f"[{label}]({href})"))
        else:
            out.extend(self.blocks(fig, page))
        if caption is not None and caption.text().strip():
            out.append(("p", "*" + caption.text().strip() + "*"))
        return out

    def cell_text(self, cell, path):
        text = self.inline(cell, path)
        text = re.sub(r"\s*\n\s*", " ", text).strip()
        return text.replace("|", "\\|")

    def simple_table(self, table, path):
        rows = []
        for tr in table.findall("tr"):
            cells = []
            for td in tr.elements():
                if td.tag not in ("td", "th"):
                    continue
                text = self.cell_text(td, path)
                color = color_of(td) or color_of(tr)
                cell = (f"{{{color}}} " if color else "") + text
                if not rows:
                    # El ancho de cada columna, como estaba en Notion: lo lleva la primera fila.
                    m = re.search(r"width:\s*(\d+)(?:\.\d+)?px", td.attrs.get("style", ""))
                    # Sin ancho propio, Notion le da 120 a la columna.
                    wide = m.group(1) if m and 20 <= int(m.group(1)) <= 2000 else "120"
                    cell = "{w:" + wide + "} " + cell
                cells.append(cell.rstrip() if not text else cell)
            if cells:
                rows.append(cells)
        if not rows:
            return ""
        width = max(len(r) for r in rows)
        rows = [r + [""] * (width - len(r)) for r in rows]
        lines = ["| " + " | ".join(rows[0]) + " |", "|" + "|".join(" --- " for _ in range(width)) + "|"]
        lines += ["| " + " | ".join(r) + " |" for r in rows[1:]]
        return "\n".join(lines)

    # ---- Bases de datos

    TYPES = {"font": "title", "description": "text", "arrow-circle-down": "select", "list": "multi_select",
             "hashtag": "number", "calendar": "date", "clock": "date", "checkmark-square": "checkbox",
             "checkbox": "checkbox", "link": "url", "burst": "select"}

    def database(self, table, page, db_id, title):
        """Crea la base de datos y sus filas. `title` nulo: la propia página es la base de datos."""
        own_page = title is None
        if own_page or not db_id:
            db_id = db_id or page["id"]
        if own_page:
            db_id = page["id"]
        heads = []
        used = set()
        head = table.find("thead")
        for th in (head.findall("th") if head is not None else []):
            name = th.text().strip() or "Campo"
            icon = th.find("img")
            kind = "text"
            if icon is not None:
                m = re.search(r"/icons/([a-z0-9-]+)_", icon.attrs.get("src", ""))
                kind = self.TYPES.get(m.group(1), "text") if m else "text"
            heads.append({"id": slug(name, used), "name": name, "type": kind, "options": {}})
        if not any(h["type"] == "title" for h in heads) and heads:
            heads[0]["type"] = "title"
        body = table.find("tbody")
        rows = []
        for tr in (body.elements() if body is not None else []):
            if tr.tag != "tr":
                continue
            cells = [td for td in tr.elements() if td.tag == "td"]
            row = {"id": hexid(tr.attrs.get("id")), "title": "", "props": {}}
            for h, td in zip(heads, cells):
                if h["type"] == "title" or td.has("cell-title"):
                    row["title"] = re.sub(r"\s+", " ", td.text()).strip()
                    continue
                picked = td.findall("span", "selected-value") + td.findall("span", "status-value")
                box = td.find("input") or td.find(None, "checkbox")
                if picked:
                    if h["type"] not in ("select", "multi_select"):
                        h["type"] = "multi_select" if len(picked) > 1 else "select"
                    if len(picked) > 1:
                        h["type"] = "multi_select"
                    names = []
                    for s in picked:
                        name = s.text().strip()
                        if not name:
                            continue
                        col = next((c.split("-")[-1] for c in s.classes if c.startswith("select-value-color-")), "gray")
                        h["options"].setdefault(name, col if col in COLORS else "gray")
                        names.append(name)
                    row["props"][h["id"]] = names
                elif box is not None:
                    h["type"] = "checkbox"
                    row["props"][h["id"]] = ("checked" in box.attrs) or box.has("checkbox-on")
                else:
                    link = td.find("a")
                    text = re.sub(r"\s*\n\s*", " ", td.text()).strip()
                    if h["type"] == "url" and link is not None:
                        text = link.attrs.get("href", text)
                    if text:
                        row["props"][h["id"]] = text
            rows.append(row)
        # Ajusta los valores al tipo final de cada campo.
        schema = []
        for h in heads:
            entry = {"id": h["id"], "name": h["name"], "type": h["type"]}
            if h["type"] in ("select", "multi_select"):
                entry["options"] = [{"name": n, "color": c} for n, c in h["options"].items()]
            schema.append(entry)
            numeric = h["type"] == "number"
            for row in rows:
                v = row["props"].get(h["id"])
                if v is None:
                    continue
                if h["type"] == "select" and isinstance(v, list):
                    row["props"][h["id"]] = v[0] if v else ""
                elif h["type"] == "multi_select" and not isinstance(v, list):
                    row["props"][h["id"]] = [str(v)]
                elif numeric and isinstance(v, str):
                    try:
                        row["props"][h["id"]] = float(v.replace(".", "").replace(",", ".")) if re.match(r"^-?[\d.]+,\d+$", v) else float(v)
                    except ValueError:
                        numeric = False
            if h["type"] == "number" and not numeric:
                entry["type"] = "text"
                for row in rows:
                    v = row["props"].get(h["id"])
                    if isinstance(v, float):
                        row["props"][h["id"]] = str(int(v)) if v == int(v) else str(v)
            if entry["type"] == "date":
                entry["type"] = "text"  # Notion escribe las fechas en texto libre; se conservan tal cual
        if own_page:
            page["meta"]["type"] = "database"
            page["meta"]["schema"] = schema
            page["meta"]["view"] = {"kind": "table"}
        else:
            self.pages[db_id] = {"id": db_id, "path": page["path"], "links": [], "content": "",
                                 "meta": {"id": db_id, "title": title or "Base de datos", "type": "database", "parent": page["id"],
                                          "order": 900 + len(page["links"]), "archived": False, "created": self.now, "updated": self.now,
                                          "schema": schema, "view": {"kind": "table"}}}
        for i, row in enumerate(rows):
            if not row["id"]:
                row["id"] = hashlib.md5(f"{db_id}-{i}".encode()).hexdigest()
            self.row_info[row["id"]] = {"parent": db_id, "order": i + 1, "props": row["props"], "title": row["title"]}
        return "" if own_page else f"<!-- base:{db_id} -->"

    # ---- Páginas

    def load(self, pid):
        path = self.files[pid]
        root = parse(path)
        article = root.find("article")
        if article is None:
            return None
        header = article.find("header")
        body = article.find("div", "page-body")
        title_node = article.find("h1", "page-title")
        meta = {"id": pid, "title": re.sub(r"\s+", " ", title_node.text()).strip() if title_node is not None else "",
                "type": "page", "order": 0, "archived": False, "created": self.now, "updated": self.now}
        page = {"id": pid, "path": path, "meta": meta, "links": [], "content": ""}
        if header is not None:
            holder = header.find("div", "page-header-icon")
            if holder is not None:
                emoji = holder.find("span", "icon")
                image = holder.find("img", "icon")
                if emoji is not None and emoji.attrs.get("data-emoji"):
                    meta["icon"] = emoji.attrs["data-emoji"]
                elif image is not None:
                    name = self.attach(image.attrs.get("src", ""), path)
                    if name:
                        meta["icon"] = "adjunto:" + name
            cover = header.find("img", "page-cover-image")
            if cover is not None:
                name = self.attach(cover.attrs.get("src", ""), path)
                if name:
                    meta["cover"] = "adjunto:" + name
        self.pages[pid] = page
        if body is not None:
            parts = self.blocks(body, page)
            text, prev = [], None
            for kind, block in parts:
                if kind == "blank":
                    # Solo un hueco seguido, y nunca pegado a un enlace a subpágina (ahí no se vería).
                    if text and prev not in ("blank", "link"):
                        text.append("\n")
                        prev = "blank"
                    continue
                if not block.strip():
                    continue
                if text:
                    text.append("\n")
                text.append(block)
                prev = kind
            page["content"] = "".join(text).strip()
        return page

    def run(self, dry=False, inside=None):
        self.row_info = {}
        self.scan()
        if not self.files:
            raise SystemExit("No encuentro páginas de Notion en esa carpeta. ¿Es la exportación en HTML, ya descomprimida?")
        for pid in list(self.files):
            try:
                self.load(pid)
            except Exception as error:  # una página rara no debe parar el resto
                self.notes.append(f"No se pudo leer {os.path.basename(self.files[pid])}: {error}")
        # Quién es hijo de quién: primero las filas de bases de datos, luego los enlaces, luego las carpetas.
        parent, order = {}, {}
        for rid, info in self.row_info.items():
            parent[rid] = info["parent"]
            order[rid] = info["order"]
            if rid in self.pages:
                self.pages[rid]["meta"]["props"] = info["props"]
                if not self.pages[rid]["meta"]["title"]:
                    self.pages[rid]["meta"]["title"] = info["title"]
            else:
                self.pages[rid] = {"id": rid, "path": "", "links": [], "content": "",
                                   "meta": {"id": rid, "title": info["title"], "type": "page", "archived": False,
                                            "created": self.now, "updated": self.now, "props": info["props"]}}
        for pid, page in list(self.pages.items()):
            if not page["path"] or pid not in self.files:
                continue
            folder = self.own_folder(self.files[pid], pid)
            for i, target in enumerate(page["links"]):
                if target not in parent and os.path.dirname(self.files[target]) == folder:
                    parent[target] = pid
                    order[target] = i + 1
        for pid in self.files:
            if pid in parent or pid not in self.pages:
                continue
            owner = self.folder.get(os.path.dirname(self.files[pid]))
            if owner and owner != pid:
                parent[pid] = owner
                order[pid] = 500
        roots = [pid for pid in self.pages if pid not in parent and self.pages[pid]["meta"].get("parent") is None]
        last = 0
        if os.path.isdir(self.pages_dir):
            for name in os.listdir(self.pages_dir):
                try:
                    head = open(os.path.join(self.pages_dir, name), encoding="utf-8").read().split("\n---\n")[0]
                    meta = json.loads(head[head.index("{"):])
                    if not meta.get("parent"):
                        last = max(last, meta.get("order", 0))
                except Exception:
                    pass
        for i, pid in enumerate(roots):
            order[pid] = last + 1 + i
        host_path = os.path.join(self.pages_dir, inside + ".md") if inside else None
        if inside:
            if not os.path.isfile(host_path):
                raise SystemExit(f"No existe la página «{inside}» en esa carpeta de datos.")
            for i, pid in enumerate(roots):
                parent[pid] = inside
                order[pid] = 100 + i
        counts = {"paginas": 0, "bases": 0, "filas": len(self.row_info)}
        os.makedirs(self.pages_dir, exist_ok=True)
        for pid, page in self.pages.items():
            meta = page["meta"]
            if pid in parent:
                meta["parent"] = parent[pid]
            meta["order"] = order.get(pid, meta.get("order", 0))
            counts["bases" if meta["type"] == "database" else "paginas"] += 1
            if dry:
                continue
            text = "---\n" + json.dumps(meta, ensure_ascii=False, indent=2, sort_keys=True) + "\n---\n\n" + page["content"] + "\n"
            with open(os.path.join(self.pages_dir, pid + ".md"), "w", encoding="utf-8") as f:
                f.write(text)
        if inside and not dry:
            # Lo importado se enlaza al final de la página que lo acoge, como cualquier subpágina.
            host = open(host_path, encoding="utf-8").read().rstrip("\n")
            missing = [f"<!-- pagina:{pid} -->" for pid in roots if f"<!-- pagina:{pid}" not in host]
            if missing:
                with open(host_path, "w", encoding="utf-8") as f:
                    f.write(host + "\n\n" + "\n".join(missing) + "\n")
        counts["adjuntos"] = len(self.attached)
        counts["raices"] = [self.pages[r]["meta"]["title"] for r in roots]
        return counts


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 2:
        raise SystemExit(__doc__)
    importer = Importer(args[0], args[1])
    inside = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--dentro=")), None)
    result = importer.run(dry="--probar" in sys.argv, inside=inside)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    for note in importer.notes[:40]:
        print("AVISO:", note)
