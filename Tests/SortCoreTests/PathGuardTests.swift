import Foundation
import Testing
@testable import SortCore

@Suite struct PathGuardTests {
    @Test func rejectsTraversalAndAbsolutePaths() {
        for bad in ["../etc", "Finance/../../x", "/etc/passwd", "~/Library", "a/../b", "\\Windows"] {
            #expect(throws: SortError.self) { try PathGuard.relativeComponents(bad) }
        }
    }

    @Test func sanitizesComponents() throws {
        #expect(try PathGuard.relativeComponents("Finance/Invoices") == ["Finance", "Invoices"])
        #expect(try PathGuard.relativeComponents("./Work//Docs/") == ["Work", "Docs"])
        #expect(PathGuard.sanitizeComponent(".hidden") == "hidden")
        #expect(PathGuard.sanitizeComponent("a:b") == "a-b")
        #expect(PathGuard.sanitizeComponent("Inv\u{202E}fdp.exe") == "Invfdp.exe")
        #expect(PathGuard.sanitizeComponent("\u{0000}\u{0007}") == nil)
        #expect(PathGuard.sanitizeComponent("..") == nil)
        #expect(PathGuard.sanitizeComponent(String(repeating: "a", count: 400))!.utf8.count == 255)
    }

    @Test func rejectsTooDeep() {
        #expect(throws: SortError.self) { try PathGuard.relativeComponents("a/b/c/d/e/f/g") }
    }

    @Test func resolveBlocksSymlinkEscape() throws {
        let t = try TempDir()
        let root = try t.dir("dest")
        let outside = try t.dir("outside")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: outside)
        #expect(throws: SortError.self) { try PathGuard.resolve(["Link", "Sub"], under: root) }
        let ok = try PathGuard.resolve(["Finance", "Bills"], under: root)
        #expect(ok.path.hasPrefix(root.path))
    }

    @Test func fileNameKeepsExtension() {
        #expect(PathGuard.fileName(suggested: "Amazon Order Receipt", original: "IMG_8392.png") == "Amazon Order Receipt.png")
        #expect(PathGuard.fileName(suggested: "Receipt.png", original: "IMG.png") == "Receipt.png")
        #expect(PathGuard.fileName(suggested: "../../evil", original: "a.pdf") == "-..-evil.pdf" || !PathGuard.fileName(suggested: "../../evil", original: "a.pdf").contains("/"))
        #expect(PathGuard.fileName(suggested: nil, original: "a.pdf") == "a.pdf")
        #expect(PathGuard.fileName(suggested: "   ", original: "a.pdf") == "a.pdf")
    }

    @Test func protectsSystemLocations() {
        #expect(PathGuard.isProtectedLocation(URL(fileURLWithPath: "/System/Library")))
        #expect(PathGuard.isProtectedLocation(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")))
        #expect(!PathGuard.isProtectedLocation(FileManager.default.temporaryDirectory.appendingPathComponent("x")))
    }

    @Test func redactsKeys() {
        let s = Redactor.redact("failed with key=AIzaSyA1234567890abcdefghijklmnop and x-goog-api-key: secret123")
        #expect(!s.contains("AIzaSy"))
        #expect(!s.contains("secret123"))
    }
}
