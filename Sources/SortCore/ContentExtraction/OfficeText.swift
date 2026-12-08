import Foundation

/// Text from OOXML (docx/xlsx/pptx) and OpenDocument files, read directly from
/// their ZIP containers with no external tools.
enum OfficeText {
    static let extensions: Set<String> = ["docx", "docm", "dotx", "xlsx", "xlsm", "pptx", "pptm", "odt", "ods", "odp"]

    static func isOffice(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    struct Result {
        var text: String
        var metadata: [String: String]
        var created: Date?
        var encrypted: Bool
    }

    static func extract(_ url: URL, maxChars: Int = 8000) -> Result? {
        guard let zip = try? ZipReader(url: url) else {
            // Password-protected OOXML files are OLE compound documents, not ZIPs.
            if let h = try? FileHandle(forReadingFrom: url), let head = try? h.read(upToCount: 8) {
                try? h.close()
                if head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
                    return Result(text: "", metadata: [:], created: nil, encrypted: true)
                }
            }
            return nil
        }
        defer { zip.close() }
        let ext = url.pathExtension.lowercased()
        var parts: [String] = []
        var meta: [String: String] = [:]

        switch ext {
        case "docx", "docm", "dotx":
            if let xml = zip.text(named: "word/document.xml") { parts.append(paragraphs(xml, paragraphTag: "w:p")) }
        case "xlsx", "xlsm":
            if let wb = zip.text(named: "xl/workbook.xml") {
                let sheets = matches(#"<sheet [^>]*name="([^"]+)""#, in: wb)
                if !sheets.isEmpty { meta["sheets"] = sheets.prefix(20).joined(separator: ", ") }
            }
            if let ss = zip.text(named: "xl/sharedStrings.xml") {
                parts.append(matches(#"<t[^>]*>([^<]*)</t>"#, in: ss).prefix(800).joined(separator: " | "))
            }
        case "pptx", "pptm":
            let slides = zip.entries.map(\.name)
                .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            meta["slides"] = String(slides.count)
            for s in slides.prefix(12) {
                if let xml = zip.text(named: s) { parts.append(paragraphs(xml, paragraphTag: "a:p")) }
            }
        default: // OpenDocument
            if let xml = zip.text(named: "content.xml") { parts.append(paragraphs(xml, paragraphTag: "text:p")) }
        }

        var created: Date?
        if let core = zip.text(named: "docProps/core.xml") ?? zip.text(named: "meta.xml") {
            if let title = matches(#"<dc:title>([^<]*)</dc:title>"#, in: core).first, !title.isEmpty { meta["title"] = title }
            if let author = matches(#"<dc:creator>([^<]*)</dc:creator>"#, in: core).first, !author.isEmpty { meta["author"] = author }
            if let c = matches(#"<dcterms:created[^>]*>([^<]*)</dcterms:created>"#, in: core).first
                ?? matches(#"<meta:creation-date>([^<]*)</meta:creation-date>"#, in: core).first {
                created = ISO8601DateFormatter().date(from: c)
            }
        }
        let text = String(parts.joined(separator: "\n").prefix(maxChars))
        return Result(text: unescape(text), metadata: meta, created: created, encrypted: false)
    }

    static func paragraphs(_ xml: String, paragraphTag: String) -> String {
        let withBreaks = xml.replacingOccurrences(of: "</\(paragraphTag)>", with: "\n")
        return withBreaks.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }

    static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range(at: 1), in: s).map { unescape(String(s[$0])) }
        }
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Pages, Numbers and Keynote documents (flat ZIP or package folder).
enum IWork {
    static let extensions: Set<String> = ["pages", "numbers", "key"]

    static func isIWork(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func previewImage(_ url: URL) -> Data? {
        let candidates = ["preview.jpg", "QuickLook/Thumbnail.jpg", "preview-web.jpg", "QuickLook/Preview.jpg"]
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            for c in candidates {
                if let d = try? Data(contentsOf: url.appendingPathComponent(c)) { return d }
            }
            return nil
        }
        guard let zip = try? ZipReader(url: url) else { return nil }
        defer { zip.close() }
        for c in candidates {
            if let e = zip.entry(named: c), let d = try? zip.data(for: e) { return d }
        }
        return nil
    }
}
