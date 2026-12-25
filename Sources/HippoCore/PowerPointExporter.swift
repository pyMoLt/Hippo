import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes slides as a PowerPoint file (.pptx) with real text boxes, tables, pictures and speaker notes, so that Keynote,
/// PowerPoint and LibreOffice can edit it.
public enum PowerPointExporter {
    public enum ExportError: Error, LocalizedError {
        case packingFailed(String)
        public var errorDescription: String? {
            switch self { case .packingFailed(let message): return "PowerPoint-Datei konnte nicht geschrieben werden: %@".localizedText(message) }
        }
    }

    public static func write(_ pages: [SlidePage], title: String, accent: SlideColor, to destination: URL) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hippo-pptx-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        func save(_ path: String, _ content: String) throws {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((header + content).utf8).write(to: url)
        }

        var media: [String: String] = [:]
        for case .picture(let path, _, _) in pages.flatMap(\.elements) where media[path] == nil {
            guard let data = pictureData(path) else { continue }
            let name = "image\(media.count + 1).\(data.type)"
            let url = folder.appendingPathComponent("ppt/media/\(name)")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.data.write(to: url)
            media[path] = name
        }

        let numbers = pages.indices.map { $0 + 1 }
        try save("[Content_Types].xml", """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/>\
        <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/><Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>\
        <Override PartName="/ppt/notesMasters/notesMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesMaster+xml"/><Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/><Override PartName="/ppt/theme/theme2.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>\
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>\
        \(numbers.map { "<Override PartName=\"/ppt/slides/slide\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>" }.joined())\
        \(numbers.filter { !pages[$0 - 1].notes.isEmpty }.map { "<Override PartName=\"/ppt/notesSlides/notesSlide\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml\"/>" }.joined())</Types>
        """)
        try save("_rels/.rels", relationships([("officeDocument", "ppt/presentation.xml"), ("extended-properties", "docProps/app.xml")], coreProperties: "docProps/core.xml"))
        let now = ISO8601DateFormatter().string(from: Date())
        try save("docProps/core.xml", """
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(escaped(title))</dc:title><dc:creator>Hippo</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">\(now)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(now)</dcterms:modified></cp:coreProperties>
        """)
        try save("docProps/app.xml", "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>Hippo</Application><Slides>\(pages.count)</Slides></Properties>")

        try save("ppt/presentation.xml", """
        <p:presentation \(namespaces) saveSubsetFonts="1"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:notesMasterIdLst><p:notesMasterId r:id="rId2"/></p:notesMasterIdLst>\
        <p:sldIdLst>\(numbers.map { "<p:sldId id=\"\(255 + $0)\" r:id=\"rId\($0 + 3)\"/>" }.joined())</p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """)
        try save("ppt/_rels/presentation.xml.rels", relationships([("slideMaster", "slideMasters/slideMaster1.xml"), ("notesMaster", "notesMasters/notesMaster1.xml"), ("theme", "theme/theme1.xml")]
            + numbers.map { ("slide", "slides/slide\($0).xml") }))
        try save("ppt/theme/theme1.xml", theme(accent))
        try save("ppt/theme/theme2.xml", theme(accent))
        try save("ppt/slideMasters/slideMaster1.xml", """
        <p:sldMaster \(namespaces)><p:cSld><p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\(groupStart)\(placeholders)</p:spTree></p:cSld>\
        <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>\
        <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle><a:lvl1pPr algn="l"><a:buNone/><a:defRPr sz="2700" b="1"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>\
        <p:bodyStyle><a:lvl1pPr marL="228600" indent="-228600" algn="l"><a:buChar char="•"/><a:defRPr sz="2000"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr></p:bodyStyle><p:otherStyle/></p:txStyles></p:sldMaster>
        """)
        try save("ppt/slideMasters/_rels/slideMaster1.xml.rels", relationships([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")]))
        try save("ppt/slideLayouts/slideLayout1.xml", """
        <p:sldLayout \(namespaces) type="obj" preserve="1"><p:cSld name="Hippo"><p:spTree>\(groupStart)\(placeholders)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
        """)
        try save("ppt/slideLayouts/_rels/slideLayout1.xml.rels", relationships([("slideMaster", "../slideMasters/slideMaster1.xml")]))
        try save("ppt/notesMasters/notesMaster1.xml", """
        <p:notesMaster \(namespaces)><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree>\(groupStart)\(notesShapes(nil))</p:spTree></p:cSld>\
        <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/></p:notesMaster>
        """)
        try save("ppt/notesMasters/_rels/notesMaster1.xml.rels", relationships([("theme", "../theme/theme2.xml")]))

        for (i, page) in pages.enumerated() {
            let n = i + 1
            var links = [("slideLayout", "../slideLayouts/slideLayout1.xml")]
            if !page.notes.isEmpty { links.append(("notesSlide", "../notesSlides/notesSlide\(n).xml")) }
            var shapes = "", id = 2
            for element in page.elements {
                switch element {
                case .picture(let path, let rect, let description):
                    guard let name = media[path] else { continue }
                    links.append(("image", "../media/\(name)"))
                    shapes += """
                    <p:pic><p:nvPicPr><p:cNvPr id="\(id)" name="Bild \(id)" descr="\(escaped(description))"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>\
                    <p:blipFill><a:blip r:embed="rId\(links.count)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>\(place(rect))<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>
                    """
                case .box(let rect, let radius, let color): shapes += box(rect, radius, color, id: id)
                case .text(let text): shapes += textBox(text, id: id)
                case .table(let table): shapes += tableFrame(table, id: id)
                }
                id += 1
            }
            try save("ppt/slides/slide\(n).xml", """
            <p:sld \(namespaces)><p:cSld><p:bg><p:bgPr>\(fill(page.background))<a:effectLst/></p:bgPr></p:bg><p:spTree>\(groupStart)\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
            """)
            try save("ppt/slides/_rels/slide\(n).xml.rels", relationships(links))
            guard !page.notes.isEmpty else { continue }
            try save("ppt/notesSlides/notesSlide\(n).xml", """
            <p:notes \(namespaces)><p:cSld><p:spTree>\(groupStart)\(notesShapes(page.notes))</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>
            """)
            try save("ppt/notesSlides/_rels/notesSlide\(n).xml.rels", relationships([("notesMaster", "../notesMasters/notesMaster1.xml"), ("slide", "../slides/slide\(n).xml")]))
        }
        try pack(folder, to: destination)
    }

    // MARK: Shapes

    /// 1280 points across are 13.33 inches.
    private static func emu(_ value: CGFloat) -> Int { Int((value * 9525).rounded()) }
    /// Hundredths of a point of type.
    private static func typeSize(_ value: CGFloat) -> Int { Int((value * 75).rounded()) }

    private static func place(_ rect: CGRect, tag: String = "a:xfrm") -> String {
        "<\(tag)><a:off x=\"\(emu(rect.minX))\" y=\"\(emu(rect.minY))\"/><a:ext cx=\"\(emu(rect.width))\" cy=\"\(emu(rect.height))\"/></\(tag)>"
    }

    private static func fill(_ color: SlideColor) -> String { "<a:solidFill><a:srgbClr val=\"\(color.hex)\"/></a:solidFill>" }

    private static func box(_ rect: CGRect, _ radius: CGFloat, _ color: SlideColor, id: Int) -> String {
        let side = min(rect.width, rect.height)
        let shape = radius <= 0 ? "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"
            : radius >= side / 2 && rect.width == rect.height ? "<a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom>"
            : "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val \(min(50_000, Int(radius / side * 100_000)))\"/></a:avLst></a:prstGeom>"
        return "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Form \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>\(place(rect))\(shape)\(fill(color))<a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
    }

    private static func textBox(_ text: SlideText, id: Int) -> String {
        let kind: (properties: String, placeholder: String, name: String) = switch text.role {
        case .title: ("<p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr>", "<p:nvPr><p:ph type=\"title\"/></p:nvPr>", "Titel")
        case .body: ("<p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr>", "<p:nvPr><p:ph type=\"body\" idx=\"1\"/></p:nvPr>", "Inhalt")
        case .other: ("<p:cNvSpPr txBox=\"1\"/>", "<p:nvPr/>", "Text")
        }
        return """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="\(kind.name) \(id)"/>\(kind.properties)\(kind.placeholder)</p:nvSpPr><p:spPr>\(place(text.rect))<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>\
        <p:txBody><a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0" anchor="\(text.isCentered ? "ctr" : "t")"><a:noAutofit/></a:bodyPr><a:lstStyle/>\
        \(text.paragraphs.map { paragraph($0, size: text.size, color: text.color, alignment: text.alignment, bullet: text.bullets, spacing: text.spacing) }.joined())</p:txBody></p:sp>
        """
    }

    private static func paragraph(_ runs: [SlideRun], size: CGFloat, color: SlideColor, alignment: SlideText.Alignment = .left, bullet: SlideColor? = nil, spacing: CGFloat = 0) -> String {
        let indent = bullet == nil ? 0 : emu(SlideText.indent(size))
        let align = alignment == .left ? "l" : alignment == .center ? "ctr" : "r"
        let dot = bullet.map { "<a:buClr><a:srgbClr val=\"\($0.hex)\"/></a:buClr><a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/>" } ?? "<a:buNone/>"
        let text = runs.filter { !$0.text.isEmpty }.map { run in
            "<a:r><a:rPr sz=\"\(typeSize(size))\" b=\"\(run.isBold ? 1 : 0)\"\(run.isCitation ? " baseline=\"30000\"" : "") dirty=\"0\">\(fill(run.color ?? color))<a:latin typeface=\"Arial\"/><a:cs typeface=\"Arial\"/></a:rPr><a:t>\(escaped(run.text))</a:t></a:r>"
        }.joined()
        return """
        <a:p><a:pPr marL="\(indent)" indent="\(-indent)" algn="\(align)"><a:lnSpc><a:spcPts val="\(typeSize(SlideText.lineHeight(size)))"/></a:lnSpc><a:spcBef><a:spcPts val="0"/></a:spcBef><a:spcAft><a:spcPts val="\(typeSize(spacing))"/></a:spcAft>\(dot)</a:pPr>\(text)</a:p>
        """
    }

    private static func tableFrame(_ table: SlideTable, id: Int) -> String {
        let padding = SlideTable.padding
        let rows = table.cells.enumerated().map { r, row in
            "<a:tr h=\"\(emu(table.rowHeights[r]))\">" + row.map { runs in
                """
                <a:tc><a:txBody><a:bodyPr/><a:lstStyle/>\(paragraph(runs, size: table.size, color: .ink))</a:txBody>\
                <a:tcPr marL="\(emu(padding.width))" marR="\(emu(padding.width))" marT="\(emu(padding.height))" marB="\(emu(padding.height))" anchor="ctr">\(["L", "R", "T", "B"].map { "<a:ln\($0) w=\"0\"><a:noFill/></a:ln\($0)>" }.joined())\(fill(table.fill(row: r)))</a:tcPr></a:tc>
                """
            }.joined() + "</a:tr>"
        }.joined()
        return """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="\(id)" name="Tabelle \(id)"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>\(place(table.rect, tag: "p:xfrm"))\
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl><a:tblPr firstRow="1" bandRow="1"/><a:tblGrid>\(table.columnWidths.map { "<a:gridCol w=\"\(emu($0))\"/>" }.joined())</a:tblGrid>\(rows)</a:tbl></a:graphicData></a:graphic></p:graphicFrame>
        """
    }

    // MARK: Fixed parts

    private static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let namespaces = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
    private static let groupStart = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"

    /// Title and contents of master and layout; a slide added by hand gets the same places.
    private static var placeholders: String {
        func shape(_ id: Int, _ name: String, _ kind: String, _ rect: CGRect) -> String {
            "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph \(kind)/></p:nvPr></p:nvSpPr><p:spPr>\(place(rect))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr lIns=\"0\" tIns=\"0\" rIns=\"0\" bIns=\"0\"><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p><a:r><a:rPr/><a:t>\(name)</a:t></a:r></a:p></p:txBody></p:sp>"
        }
        return shape(2, "Titel".localizedText(), "type=\"title\"", CGRect(x: SlideLayout.area.minX, y: 46, width: SlideLayout.area.width, height: 90))
            + shape(3, "Text".localizedText(), "type=\"body\" idx=\"1\"", SlideLayout.area)
    }

    /// The small slide and the text below it. Without a text: the master.
    private static func notesShapes(_ notes: String?) -> String {
        let text = (notes ?? "Notizen".localizedText()).components(separatedBy: "\n").map { "<a:p><a:r><a:rPr sz=\"1200\" dirty=\"0\"/><a:t>\(escaped($0))</a:t></a:r></a:p>" }.joined()
        func place(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> String { notes == nil ? "<a:xfrm><a:off x=\"\(x)\" y=\"\(y)\"/><a:ext cx=\"\(w)\" cy=\"\(h)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>" : "" }
        return """
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Folie"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"\(notes == nil ? " idx=\"2\"" : "")/></p:nvPr></p:nvSpPr><p:spPr>\(place(685_800, 1_143_000, 5_486_400, 3_086_100))</p:spPr></p:sp>\
        <p:sp><p:nvSpPr><p:cNvPr id="3" name="Notizen"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" \(notes == nil ? "sz=\"quarter\" idx=\"3\"" : "idx=\"1\"")/></p:nvPr></p:nvSpPr><p:spPr>\(place(685_800, 4_400_550, 5_486_400, 3_600_450))</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/>\(text)</p:txBody></p:sp>
        """
    }

    private static func theme(_ accent: SlideColor) -> String {
        let main = accent.readable
        let accents = [main, main.mixed(with: .white, 0.35), main.mixed(with: .white, 0.6), main.mixed(with: .init(0, 0, 0), 0.3), .gray, .init(0.66, 0.66, 0.70)]
        let line = "<a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>", solid = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>", effect = "<a:effectStyle><a:effectLst/></a:effectStyle>"
        let font = "<a:latin typeface=\"Arial\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
        return """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Hippo"><a:themeElements><a:clrScheme name="Hippo"><a:dk1><a:srgbClr val="\(SlideColor.ink.hex)"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="\(SlideColor.gray.hex)"/></a:dk2><a:lt2><a:srgbClr val="\(SlideColor.tile.hex)"/></a:lt2>\
        \(accents.enumerated().map { "<a:accent\($0 + 1)><a:srgbClr val=\"\($1.hex)\"/></a:accent\($0 + 1)>" }.joined())<a:hlink><a:srgbClr val="\(main.hex)"/></a:hlink><a:folHlink><a:srgbClr val="\(SlideColor.gray.hex)"/></a:folHlink></a:clrScheme>\
        <a:fontScheme name="Hippo"><a:majorFont>\(font)</a:majorFont><a:minorFont>\(font)</a:minorFont></a:fontScheme><a:fmtScheme name="Hippo"><a:fillStyleLst>\(solid)\(solid)\(solid)</a:fillStyleLst><a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst><a:effectStyleLst>\(effect)\(effect)\(effect)</a:effectStyleLst><a:bgFillStyleLst>\(solid)\(solid)\(solid)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>
        """
    }

    private static func relationships(_ links: [(kind: String, target: String)], coreProperties: String? = nil) -> String {
        var items = links.enumerated().map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/\($1.kind)\" Target=\"\($1.target)\"/>" }
        if let coreProperties { items.append("<Relationship Id=\"rId\(links.count + 1)\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"\(coreProperties)\"/>") }
        return "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(items.joined())</Relationships>"
    }

    static func escaped(_ text: String) -> String {
        // Control characters are not allowed in XML at all.
        String(text.unicodeScalars.filter { $0.value >= 32 || $0 == "\t" || $0 == "\n" })
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Files

    /// PNG and JPEG as they are, anything else as PNG.
    private static func pictureData(_ path: String) -> (data: Data, type: String)? {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        switch CGImageSourceGetType(source) as String? {
        case UTType.png.identifier: return (data, "png")
        case UTType.jpeg.identifier: return (data, "jpg")
        default:
            let converted = NSMutableData()
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let target = CGImageDestinationCreateWithData(converted, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, image, nil)
            return CGImageDestinationFinalize(target) ? (converted as Data, "png") : nil
        }
    }

    private static func pack(_ folder: URL, to destination: URL) throws {
        let archive = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".pptx")
        defer { try? FileManager.default.removeItem(at: archive) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        // The list of contents has to come first; -X leaves out file attributes that no other program needs.
        process.arguments = ["-q", "-X", "-r", archive.path, "[Content_Types].xml", "_rels", "docProps", "ppt"]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ExportError.packingFailed(message.isEmpty ? "exit \(process.terminationStatus)" : message) }
        try Data(contentsOf: archive).write(to: destination, options: .atomic)
    }
}
