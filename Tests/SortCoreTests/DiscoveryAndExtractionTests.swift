import CoreText
import Foundation
import PDFKit
import Testing
@testable import SortCore

@Suite struct DiscoveryTests {
    @Test func doesNotFollowSymlinksAndRespectsExclusions() async throws {
        let t = try TempDir()
        try t.file("drop/a.txt")
        try t.file("drop/secret/b.txt")
        try t.file("drop/c.tmp")
        let outside = try t.dir("outside")
        try t.file("outside/escaped.txt")
        try FileManager.default.createSymbolicLink(at: t.url.appendingPathComponent("drop/link"), withDestinationURL: outside)
        let opts = DiscoveryOptions(excludedFolders: [t.url.appendingPathComponent("drop/secret").path], excludedExtensions: ["tmp"])
        let r = try await DiscoveryService().discover([t.url.appendingPathComponent("drop")], options: opts)
        #expect(r.items.map(\.name) == ["a.txt"])
        #expect(r.skipped.contains { $0.reason.contains("Symbolic") })
        #expect(r.skipped.contains { $0.reason.contains("Excluded") })
    }

    @Test func preservesDroppedFoldersWhenAsked() async throws {
        let t = try TempDir()
        try t.file("drop/x/1.txt")
        try t.file("drop/x/2.txt")
        let r = try await DiscoveryService().discover([t.url.appendingPathComponent("drop")],
                                                      options: DiscoveryOptions(preserveDroppedFolders: true))
        #expect(r.items.count == 1)
        #expect(r.items[0].unitKind == .preservedFolder)
    }

    @Test func detectsProjects() throws {
        let t = try TempDir()
        try t.file("web/index.html", "<html>")
        try t.dir("web/css")
        try t.file("node/package.json", "{}")
        #expect(LogicalUnitDetector.detect(t.url.appendingPathComponent("web")) == .website)
        #expect(LogicalUnitDetector.detect(t.url.appendingPathComponent("node")) == .softwareProject)
    }

    @Test func hashesAreStableAndContentBased() throws {
        let t = try TempDir()
        let a = try t.file("a.txt", "same"), b = try t.file("b.txt", "same"), c = try t.file("c.txt", "diff")
        #expect(try Hashing.sha256(of: a) == Hashing.sha256(of: b))
        #expect(try Hashing.sha256(of: a) != Hashing.sha256(of: c))
    }
}

@Suite struct ExtractionTests {
    @Test func readsDocxThroughZipReader() async throws {
        let t = try TempDir()
        try t.file("doc/[Content_Types].xml", "<Types/>")
        try t.file("doc/word/document.xml", "<w:document><w:body><w:p><w:r><w:t>Quarterly invoice for Acme &amp; Co</w:t></w:r></w:p></w:body></w:document>")
        try t.file("doc/docProps/core.xml", "<cp:coreProperties><dc:title>Invoice 42</dc:title><dcterms:created>2026-03-15T10:00:00Z</dcterms:created></cp:coreProperties>")
        try run("/usr/bin/zip", ["-r", "-q", "../invoice.docx", "."], cwd: t.url.appendingPathComponent("doc"))
        let r = try #require(OfficeText.extract(t.url.appendingPathComponent("invoice.docx")))
        #expect(r.text.contains("Quarterly invoice for Acme & Co"))
        #expect(r.metadata["title"] == "Invoice 42")
        #expect(r.created != nil)
    }

    @Test func listsZipWithoutExtracting() async throws {
        let t = try TempDir()
        try t.file("z/a.txt", "a")
        try t.file("z/b/c.txt", "c")
        try run("/usr/bin/zip", ["-r", "-q", "../archive.zip", "."], cwd: t.url.appendingPathComponent("z"))
        let zip = try ZipReader(url: t.url.appendingPathComponent("archive.zip"))
        defer { zip.close() }
        #expect(Set(zip.entries.filter { !$0.isDirectory }.map(\.name)) == ["a.txt", "b/c.txt"])
        #expect(zip.text(named: "b/c.txt") == "c")
        let i = try item(t.url.appendingPathComponent("archive.zip"))
        let card = await ContentExtractor().card(for: i, policy: ExtractionPolicy(includeText: true, includeImages: false, allowUploads: false))
        #expect(card.textExcerpt?.contains("b/c.txt") == true)
    }

    @Test func zipBombGuard() throws {
        let t = try TempDir()
        // 20 MB of zeros compresses ~1000:1.
        try Data(count: 20 << 20).write(to: t.url.appendingPathComponent("zeros.bin"))
        try run("/usr/bin/zip", ["-q", "bomb.zip", "zeros.bin"], cwd: t.url)
        let zip = try ZipReader(url: t.url.appendingPathComponent("bomb.zip"))
        defer { zip.close() }
        let e = try #require(zip.entry(named: "zeros.bin"))
        #expect(throws: ZipReader.ZipError.self) { try zip.data(for: e) }
    }

    @Test func extractsPDFTextAndRespectsPolicy() async throws {
        let t = try TempDir()
        let url = t.url.appendingPathComponent("bill.pdf")
        try makePDF(at: url, text: "Internet bill for December 2026. Amount due 49.99")
        let i = try item(url)
        let full = await ContentExtractor().card(for: i, policy: ExtractionPolicy(includeText: true, includeImages: true, allowUploads: false))
        #expect(full.textExcerpt?.contains("Internet bill") == true)
        #expect(full.metadata["pages"] == "1")
        let meta = await ContentExtractor().card(for: i, policy: .metadataOnly)
        #expect(meta.textExcerpt == nil)
        #expect(meta.attachments.isEmpty)
    }

    @Test func flagsSensitiveDocuments() async throws {
        let t = try TempDir()
        let url = try t.file("scan.txt", "Passport number X1234567, date of birth 1990-01-01")
        let c = await ContentExtractor().card(for: try item(url), policy: .metadataOnly)
        #expect(c.metadata["sensitive"] == "true")
    }

    func makePDF(at url: URL, text: String) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw SortError.other("pdf") }
        ctx.beginPDFPage(nil)
        let attr = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
    }
}
