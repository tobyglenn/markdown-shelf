import Cocoa

/// Writes rendered HTML as a Word document with real headings, lists, tables,
/// links and embedded local images.
@objc(MPWordExporter) final class WordExporter: NSObject {
    private struct Style {
        var bold = false, italic = false, strike = false, underline = false
        var code = false, highlight = false, link = false
        var position: String?
    }

    private struct Block {
        var style: String?
        var numbering: (id: Int, level: Int)?
        var alignment: String?
    }

    private let baseURL: URL?
    private var relations: [(id: String, type: String, target: String, external: Bool)] = []
    private var media: [(name: String, data: Data)] = []
    private var embeddedBytes = 0
    private var orderedLists: [(id: Int, start: Int)] = []
    private var nextDrawing = 1

    private init(baseURL: URL?) { self.baseURL = baseURL }

    @objc(documentDataForHTML:title:baseURL:error:)
    static func data(html: String, title: String, baseURL: URL?) throws -> Data {
        try WordExporter(baseURL: baseURL).build(html, title: title)
    }

    // MARK: Package

    private func build(_ html: String, title: String) throws -> Data {
        // Tidy drops elements it does not know, so rename the one Markdown produces.
        let known = html.replacingOccurrences(of: "<mark>", with: "<span class=\"mark\">")
            .replacingOccurrences(of: "</mark>", with: "</span>")
        let page = "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\"/><title></title></head><body>\(known)</body></html>"
        let document = try XMLDocument(data: Data(page.utf8), options: [.documentTidyHTML, .nodePreserveWhitespace])
        let body = document.rootElement()?.elements(forName: "body").first
        let content = blocks(in: body?.children ?? [], Block())

        var zip = ZipWriter()
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let main = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml"

        zip.add("[Content_Types].xml", xml + """
        <Types xmlns="\(package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="jpeg" ContentType="image/jpeg"/><Default Extension="gif" ContentType="image/gif"/><Override PartName="/word/document.xml" ContentType="\(word).document.main+xml"/><Override PartName="/word/styles.xml" ContentType="\(word).styles+xml"/><Override PartName="/word/numbering.xml" ContentType="\(word).numbering+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
        """)
        zip.add("_rels/.rels", xml + """
        <Relationships xmlns="\(package)/relationships"><Relationship Id="rId1" Type="\(office)/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="\(package)/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
        """)
        zip.add("docProps/core.xml", xml + """
        <cp:coreProperties xmlns:cp="\(package)/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(escape(title))</dc:title></cp:coreProperties>
        """)
        zip.add("word/document.xml", xml + """
        <w:document \(main) xmlns:r="\(office)" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(content)<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body></w:document>
        """)
        zip.add("word/styles.xml", xml + "<w:styles \(main)>\(Self.styles)</w:styles>")
        zip.add("word/numbering.xml", xml + "<w:numbering \(main)>\(numbering())</w:numbering>")
        let links = relations.map {
            "<Relationship Id=\"\($0.id)\" Type=\"\(office)/\($0.type)\" Target=\"\(escape($0.target))\"\($0.external ? " TargetMode=\"External\"" : "")/>"
        }.joined()
        zip.add("word/_rels/document.xml.rels", xml + """
        <Relationships xmlns="\(package)/relationships"><Relationship Id="rIdStyles" Type="\(office)/styles" Target="styles.xml"/><Relationship Id="rIdNumbering" Type="\(office)/numbering" Target="numbering.xml"/>\(links)</Relationships>
        """)
        for item in media { zip.add("word/media/" + item.name, item.data) }
        return zip.finish()
    }

    private static let styles: String = {
        func heading(_ level: Int, _ size: Int) -> String {
            "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(level)\"><w:name w:val=\"heading \(level)\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before=\"280\" w:after=\"120\"/><w:outlineLvl w:val=\"\(level - 1)\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(size)\"/></w:rPr></w:style>"
        }
        let headings = [40, 32, 28, 24, 22, 22].enumerated().map { heading($0.offset + 1, $0.element) }.joined()
        return "<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:eastAsia=\"Calibri\" w:cs=\"Calibri\"/><w:sz w:val=\"22\"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=\"160\" w:line=\"264\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>" + headings
            + "<w:style w:type=\"paragraph\" w:styleId=\"Quote\"><w:name w:val=\"Quote\"/><w:basedOn w:val=\"Normal\"/><w:qFormat/><w:pPr><w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"10\" w:color=\"BFBFBF\"/></w:pBdr><w:ind w:left=\"360\"/></w:pPr><w:rPr><w:color w:val=\"595959\"/></w:rPr></w:style>"
            + "<w:style w:type=\"paragraph\" w:styleId=\"Code\"><w:name w:val=\"Code\"/><w:basedOn w:val=\"Normal\"/><w:qFormat/><w:pPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/><w:spacing w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:rPr><w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/><w:sz w:val=\"19\"/></w:rPr></w:style>"
            + "<w:style w:type=\"paragraph\" w:styleId=\"ListParagraph\"><w:name w:val=\"List Paragraph\"/><w:basedOn w:val=\"Normal\"/><w:qFormat/><w:pPr><w:spacing w:after=\"60\"/></w:pPr></w:style>"
            + "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
    }()

    private func numbering() -> String {
        func levels(_ make: (Int) -> (String, String)) -> String {
            (0 ..< 9).map { level in
                let (format, text) = make(level)
                return "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(text)\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(720 * (level + 1))\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }.joined()
        }
        let bullets = levels { ("bullet", ["•", "◦", "▪"][$0 % 3]) }
        let numbers = levels { (["decimal", "lowerLetter", "lowerRoman"][$0 % 3], "%\($0 + 1).") }
        let ordered = orderedLists.map { list in
            "<w:num w:numId=\"\(list.id)\"><w:abstractNumId w:val=\"1\"/>" + (0 ..< 9).map {
                "<w:lvlOverride w:ilvl=\"\($0)\"><w:startOverride w:val=\"\(list.start)\"/></w:lvlOverride>"
            }.joined() + "</w:num>"
        }.joined()
        return "<w:abstractNum w:abstractNumId=\"0\">\(bullets)</w:abstractNum><w:abstractNum w:abstractNumId=\"1\">\(numbers)</w:abstractNum>"
            + "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>" + ordered
    }

    // MARK: Blocks

    private static let blockNames: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "pre", "blockquote", "table", "hr",
        "section", "article", "figure", "dl", "dt", "dd", "center", "details", "summary",
    ]

    private func name(_ node: XMLNode) -> String { (node as? XMLElement)?.name?.lowercased() ?? "" }

    private func blocks(in nodes: [XMLNode], _ block: Block) -> String {
        var result = "", inline: [XMLNode] = [], first = true
        // A list item's number belongs to its first paragraph only.
        func next() -> Block {
            var current = block
            if !first { current.numbering = nil }
            first = false
            return current
        }
        func flush() {
            let runs = trimmed(inline)
            inline = []
            if !runs.isEmpty { result += paragraph(runs, next()) }
        }
        for node in nodes {
            let tag = name(node)
            guard Self.blockNames.contains(tag), let element = node as? XMLElement else {
                if tag != "script" && tag != "style" { inline.append(node) }
                continue
            }
            flush()
            let children = element.children ?? []
            switch tag {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                result += paragraph(trimmed(children), Block(style: "Heading" + tag.dropFirst()))
            case "pre":
                result += paragraph(code(element.stringValue ?? ""), Block(style: "Code"))
            case "hr":
                result += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFBFBF\"/></w:pBdr></w:pPr></w:p>"
            case "blockquote":
                var quote = next()
                quote.style = "Quote"
                result += blocks(in: children, quote)
            case "ul", "ol":
                result += list(element, ordered: tag == "ol", level: (block.numbering?.level ?? -1) + 1)
                first = false
            case "table":
                result += table(element)
            default:
                result += blocks(in: children, next())
            }
        }
        flush()
        return result
    }

    private func list(_ element: XMLElement, ordered: Bool, level: Int) -> String {
        var id = 1
        if ordered {
            id = orderedLists.count + 2
            orderedLists.append((id, Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1))
        }
        return element.elements(forName: "li").map {
            blocks(in: $0.children ?? [], Block(style: "ListParagraph", numbering: (id, min(level, 8))))
        }.joined()
    }

    private func table(_ element: XMLElement) -> String {
        let rows = ((try? element.nodes(forXPath: ".//tr")) ?? []).compactMap { $0 as? XMLElement }
        let columns = rows.map { ($0.children ?? []).filter { $0.kind == .element }.count }.max() ?? 0
        guard columns > 0 else { return "" }
        let width = 9360 / columns
        let border = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
            "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/>"
        }.joined()
        let body = rows.map { row -> String in
            let cells = (row.children ?? []).compactMap { $0 as? XMLElement }
            let header = cells.contains { name($0) == "th" }
            let content = (0 ..< columns).map { index -> String in
                guard index < cells.count else { return "<w:tc><w:p/></w:tc>" }
                let cell = cells[index]
                var align = cell.attribute(forName: "align")?.stringValue
                if align == nil, let css = cell.attribute(forName: "style")?.stringValue {
                    align = ["center", "right"].first { css.contains($0) }
                }
                var style = Style()
                style.bold = name(cell) == "th"
                let shade = style.bold ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>" : ""
                return "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shade)</w:tcPr>"
                    + paragraph(trimmed(cell.children ?? [], style), Block(alignment: align)) + "</w:tc>"
            }.joined()
            return "<w:tr>\(header ? "<w:trPr><w:tblHeader/></w:trPr>" : "")\(content)</w:tr>"
        }.joined()
        let grid = String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns)
        return "<w:tbl><w:tblPr><w:tblW w:w=\"\(width * columns)\" w:type=\"dxa\"/><w:tblBorders>\(border)</w:tblBorders><w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/><w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>\(body)</w:tbl><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr></w:p>"
    }

    private func paragraph(_ runs: String, _ block: Block) -> String {
        var properties = ""
        if let style = block.style { properties += "<w:pStyle w:val=\"\(style)\"/>" }
        if let numbering = block.numbering {
            properties += "<w:numPr><w:ilvl w:val=\"\(numbering.level)\"/><w:numId w:val=\"\(numbering.id)\"/></w:numPr>"
        }
        if let alignment = block.alignment, ["center", "right"].contains(alignment) {
            properties += "<w:jc w:val=\"\(alignment)\"/>"
        }
        return "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")\(runs)</w:p>"
    }

    // MARK: Runs

    private func trimmed(_ nodes: [XMLNode], _ style: Style = Style()) -> String {
        var nodes = nodes[...]
        func blank(_ node: XMLNode?) -> Bool {
            node?.kind == .text && (node?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        while blank(nodes.first) { nodes.removeFirst() }
        while blank(nodes.last) { nodes.removeLast() }
        return nodes.map { runs($0, style) }.joined()
    }

    private func runs(_ node: XMLNode, _ style: Style) -> String {
        if node.kind == .text {
            let text = (node.stringValue ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            return run(text, style)
        }
        guard let element = node as? XMLElement else { return "" }
        var style = style
        switch name(element) {
        case "strong", "b": style.bold = true
        case "em", "i": style.italic = true
        case "del", "s", "strike": style.strike = true
        case "u", "ins": style.underline = true
        case "code", "kbd", "tt", "samp": style.code = true
        case "sup": style.position = "superscript"
        case "sub": style.position = "subscript"
        case "span": if element.attribute(forName: "class")?.stringValue == "mark" { style.highlight = true }
        case "br": return "<w:r><w:br/></w:r>"
        case "script", "style": return ""
        case "img": return image(element, style)
        case "input":
            guard element.attribute(forName: "type")?.stringValue == "checkbox" else { return "" }
            return run(element.attribute(forName: "checked") == nil ? "☐ " : "☑ ", style)
        case "a":
            guard let target = element.attribute(forName: "href")?.stringValue, let url = URL(string: target),
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { break }
            style.link = true
            let inner = (element.children ?? []).map { runs($0, style) }.joined()
            return "<w:hyperlink r:id=\"\(relate("hyperlink", target, external: true))\">\(inner)</w:hyperlink>"
        default: break
        }
        return (element.children ?? []).map { runs($0, style) }.joined()
    }

    private func run(_ text: String, _ style: Style) -> String {
        guard !text.isEmpty else { return "" }
        var p = ""
        if style.link { p += "<w:rStyle w:val=\"Hyperlink\"/>" }
        if style.code { p += "<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>" }
        if style.bold { p += "<w:b/>" }
        if style.italic { p += "<w:i/>" }
        if style.strike { p += "<w:strike/>" }
        if style.highlight { p += "<w:highlight w:val=\"yellow\"/>" }
        if style.underline { p += "<w:u w:val=\"single\"/>" }
        if style.code { p += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>" }
        if let position = style.position { p += "<w:vertAlign w:val=\"\(position)\"/>" }
        return "<w:r>\(p.isEmpty ? "" : "<w:rPr>\(p)</w:rPr>")<w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r>"
    }

    private func code(_ text: String) -> String {
        var text = text
        while text.hasSuffix("\n") { text.removeLast() }
        return text.components(separatedBy: "\n").map { line in
            line.components(separatedBy: "\t").map { "<w:r><w:t xml:space=\"preserve\">\(escape($0))</w:t></w:r>" }
                .joined(separator: "<w:r><w:tab/></w:r>")
        }.joined(separator: "<w:r><w:br/></w:r>")
    }

    private func image(_ element: XMLElement, _ style: Style) -> String {
        let source = element.attribute(forName: "src")?.stringValue ?? ""
        let alt = element.attribute(forName: "alt")?.stringValue ?? ""
        guard let picture = picture(source) else { return run(alt.isEmpty ? source : "[\(alt)]", style) }
        let name = "image\(media.count + 1).\(picture.type)"
        media.append((name, picture.data))
        embeddedBytes += picture.data.count
        let relation = relate("image", "media/" + name, external: false)
        let scale = min(1, 468 / max(picture.size.width, 1))   // text width in points
        let cx = Int(picture.size.width * scale * 12700), cy = Int(picture.size.height * scale * 12700)
        let id = nextDrawing
        nextDrawing += 1
        return "<w:r><w:drawing><wp:inline><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(id)\" name=\"\(name)\" descr=\"\(escape(alt))\"/><a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"\(name)\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"\(relation)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
    }

    /// Only embed an image from the local document's folder or a data URL.
    /// An imported GitHub document must never include a file from this Mac.
    private func picture(_ source: String) -> (data: Data, type: String, size: CGSize)? {
        let remaining = 128 * 1024 * 1024 - embeddedBytes
        let limit = min(ShelfLibrary.maxImage, remaining)
        guard limit > 0, media.count < 4096,
              let url = URL(string: source, relativeTo: baseURL)?.absoluteURL else { return nil }
        let data: Data
        if url.isFileURL {
            guard let base = baseURL, base.isFileURL, url.host?.isEmpty != false else { return nil }
            let folder = base.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            let file = URL(fileURLWithPath: url.path).standardizedFileURL.resolvingSymlinksInPath()
            guard file.path.hasPrefix(folder.path == "/" ? "/" : folder.path + "/"),
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, size <= limit,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let bytes = try? handle.read(upToCount: limit + 1), bytes.count == size else { return nil }
            data = bytes
        } else {
            guard url.scheme == "data", source.lowercased().hasPrefix("data:image/"), source.utf8.count <= limit * 2,
                  let bytes = try? Data(contentsOf: url), bytes.count <= limit else { return nil }
            data = bytes
        }
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
              image.size.width * image.size.height <= 64_000_000 else { return nil }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return (data, "png", image.size) }
        if data.starts(with: [0xFF, 0xD8]) { return (data, "jpeg", image.size) }
        if data.starts(with: Data("GIF8".utf8)) { return (data, "gif", image.size) }
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
              png.count <= remaining else { return nil }
        return (png, "png", image.size)
    }

    private func relate(_ type: String, _ target: String, external: Bool) -> String {
        let id = "rId\(relations.count + 1)"
        relations.append((id, type, target, external))
        return id
    }

    private func escape(_ text: String) -> String {
        // XML 1.0 has no way to write most control characters.
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 || $0 == "\t" || $0 == "\n" }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Uncompressed zip, which is all a Word package needs.
private struct ZipWriter {
    private var output = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    private static let table: [UInt32] = (0 ..< 256).map { index in
        (0 ..< 8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private static func little<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    mutating func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

    // Joined from a list: older Swift compilers give up on one long chain of `+`.
    private static func join(_ parts: Data...) -> Data {
        parts.reduce(into: Data()) { $0.append($1) }
    }

    mutating func add(_ name: String, _ data: Data) {
        var crc = UInt32.max
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = Self.table[index] ^ (crc >> 8)
        }
        crc = ~crc
        let path = Data(name.utf8), offset = UInt32(output.count), size = Self.little(UInt32(data.count))
        let zero = Self.little(UInt16(0)), version = Self.little(UInt16(20))
        let shared = Self.join(version, Self.little(UInt16(0x0800)), zero, zero, Self.little(UInt16(0x21)),
                               Self.little(crc), size, size, Self.little(UInt16(path.count)), zero)
        output.append(Self.join(Self.little(UInt32(0x0403_4B50)), shared, path, data))
        directory.append(Self.join(Self.little(UInt32(0x0201_4B50)), version, shared,
                                   Data(count: 10), Self.little(offset), path))
        count += 1
    }

    func finish() -> Data {
        let total = Self.little(count)
        return Self.join(output, directory, Self.little(UInt32(0x0605_4B50)), Data(count: 4), total, total,
                         Self.little(UInt32(directory.count)), Self.little(UInt32(output.count)), Self.little(UInt16(0)))
    }
}
