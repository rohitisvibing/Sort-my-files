import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// What the extractor may put into a card that will be sent to the model.
public struct ExtractionPolicy: Sendable {
    public var includeText: Bool
    public var includeImages: Bool
    public var allowUploads: Bool
    public var maxTextChars: Int
    public var maxImagePixel: Int
    /// Upper bound for whole-file uploads through the provider's file API.
    public var maxUploadBytes: Int64

    public init(includeText: Bool, includeImages: Bool, allowUploads: Bool,
                maxTextChars: Int = 3000, maxImagePixel: Int = 768, maxUploadBytes: Int64 = 100 << 20) {
        self.includeText = includeText
        self.includeImages = includeImages
        self.allowUploads = allowUploads
        self.maxTextChars = maxTextChars
        self.maxImagePixel = maxImagePixel
        self.maxUploadBytes = maxUploadBytes
    }

    public init(privacy: PrivacyPolicy) {
        let send = privacy.sendContents && !privacy.metadataOnly
        self.init(includeText: send, includeImages: send, allowUploads: send && privacy.allowFileUploads)
    }

    public static let metadataOnly = ExtractionPolicy(includeText: false, includeImages: false, allowUploads: false)
}

/// Stage 2: builds a compact FileCard from local content. Never executes or opens
/// files in other apps; archives are listed, never extracted.
public struct ContentExtractor: Sendable {
    public init() {}

    public func card(for item: DiscoveredItem, policy: ExtractionPolicy) async -> FileCard {
        let type = UTType(item.typeIdentifier) ?? .data
        var card = FileCard(itemID: item.id, fileName: item.name, typeIdentifier: item.typeIdentifier,
                            typeDescription: type.localizedDescription ?? type.identifier, size: item.size,
                            created: item.created, modified: item.modified, unitKind: item.unitKind)
        var local = LocalContent()

        if item.kind == .logicalUnit {
            await extractUnit(item, type: type, into: &local, policy: policy)
        } else if type.conforms(to: .pdf) {
            extractPDF(item.url, into: &local, policy: policy)
        } else if type.conforms(to: .image) {
            extractImage(item.url, into: &local, policy: policy)
        } else if OfficeText.isOffice(item.url) {
            extractOffice(item.url, into: &local)
        } else if IWork.isIWork(item.url) {
            await extractIWork(item.url, into: &local, policy: policy)
        } else if type.conforms(to: .zip) || type.conforms(to: .archive) {
            extractArchive(item.url, into: &local)
        } else if type.conforms(to: .audiovisualContent) {
            await extractAV(item.url, type: type, size: item.size, into: &local, policy: policy)
        } else if Self.isTextLike(type) {
            extractText(item.url, type: type, into: &local)
        } else {
            if policy.includeImages, let img = await ImageTools.quickLookThumbnail(of: item.url, maxPixel: policy.maxImagePixel) {
                local.images.append(img)
            }
            local.unreadable = local.images.isEmpty
        }

        // Dates found in content are only trusted when they come from structured metadata
        // or a single clear date near the top of a document.
        card.contentDate = local.metadataDate ?? local.text.flatMap(Self.detectDate)
        card.metadata = local.metadata
        if Sensitivity.looksSensitive(name: item.name, text: local.text) {
            card.metadata["sensitive"] = "true"
        }
        if policy.includeText, let text = local.text, !text.isEmpty {
            card.textExcerpt = String(Self.collapse(text).prefix(policy.maxTextChars))
        }
        if policy.includeImages {
            card.attachments = local.images.prefix(3).compactMap {
                ImageTools.jpeg($0).map { FileCard.Attachment.inline(mimeType: "image/jpeg", data: $0) }
            }
        }
        if policy.allowUploads, let upload = local.upload, item.size <= policy.maxUploadBytes {
            card.attachments.append(.uploadFile(url: upload.url, mimeType: upload.mime))
        }
        card.metadataOnly = local.unreadable || (card.textExcerpt == nil && card.attachments.isEmpty && !local.hasStructure)
        if local.encrypted { card.metadata["encrypted"] = "true" }
        return card
    }

    // MARK: - Adapters

    struct LocalContent {
        var text: String?
        var images: [CGImage] = []
        var metadata: [String: String] = [:]
        var metadataDate: Date?
        var upload: (url: URL, mime: String)?
        var unreadable = false
        var encrypted = false
        /// Names/listings are useful even without content (archives, units).
        var hasStructure = false
    }

    static func isTextLike(_ type: UTType) -> Bool {
        [UTType.text, .sourceCode, .json, .xml, .html, .commaSeparatedText, .tabSeparatedText, .yaml,
         .propertyList, .script, .shellScript]
            .contains { type.conforms(to: $0) }
    }

    func extractText(_ url: URL, type: UTType, into c: inout LocalContent) {
        guard let h = try? FileHandle(forReadingFrom: url) else { c.unreadable = true; return }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 64 * 1024) else { c.unreadable = true; return }
        var text = String(decoding: data, as: UTF8.self)
        if type.conforms(to: .html) || type.conforms(to: .xml) { text = Self.stripTags(text) }
        if type.conforms(to: .commaSeparatedText) {
            c.metadata["columns"] = text.split(separator: "\n").first.map { String($0.prefix(300)) }
        }
        c.text = text
    }

    func extractPDF(_ url: URL, into c: inout LocalContent, policy: ExtractionPolicy) {
        guard let doc = PDFDocument(url: url) else { c.unreadable = true; return }
        if doc.isEncrypted && doc.isLocked { c.encrypted = true; c.unreadable = true; return }
        c.metadata["pages"] = String(doc.pageCount)
        let attrs = doc.documentAttributes ?? [:]
        if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String, !t.isEmpty { c.metadata["title"] = String(t.prefix(200)) }
        if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String, !a.isEmpty { c.metadata["author"] = String(a.prefix(100)) }
        var text = ""
        for i in 0..<min(doc.pageCount, 4) {
            text += (doc.page(at: i)?.string ?? "") + "\n"
            if text.count > 8000 { break }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 40, let page = doc.page(at: 0) {
            // Scanned PDF: render page 1 and recognize text on-device.
            let image = page.thumbnail(of: CGSize(width: 1400, height: 1400), for: .mediaBox)
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                c.text = ImageTools.recognizeText(in: cg, accurate: true)
                if policy.includeImages, let small = page.thumbnail(of: CGSize(width: policy.maxImagePixel, height: policy.maxImagePixel), for: .mediaBox)
                    .cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    c.images.append(small)
                }
            }
        } else {
            c.text = trimmed
        }
        if (c.text ?? "").isEmpty { c.upload = (url, "application/pdf") }
    }

    func extractImage(_ url: URL, into c: inout LocalContent, policy: ExtractionPolicy) {
        let props = ImageTools.imageProperties(of: url)
        if let w = props[kCGImagePropertyPixelWidth as String] as? Int, let h = props[kCGImagePropertyPixelHeight as String] as? Int {
            c.metadata["dimensions"] = "\(w)×\(h)"
        }
        c.metadataDate = ImageTools.exifDate(props)
        if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
           let model = tiff[kCGImagePropertyTIFFModel as String] as? String {
            c.metadata["camera"] = model
        }
        guard let thumb = ImageTools.thumbnail(of: url, maxPixel: max(policy.maxImagePixel, 1024)) else {
            c.unreadable = true; return
        }
        // Screenshots and photos of documents carry most meaning in their text.
        c.text = ImageTools.recognizeText(in: thumb)
        if policy.includeImages, let small = ImageTools.thumbnail(of: url, maxPixel: policy.maxImagePixel) {
            c.images.append(small)
        }
    }

    func extractOffice(_ url: URL, into c: inout LocalContent) {
        guard let result = OfficeText.extract(url) else { c.unreadable = true; return }
        c.text = result.text
        c.metadata.merge(result.metadata) { a, _ in a }
        c.metadataDate = result.created
        c.encrypted = result.encrypted
        if result.encrypted { c.unreadable = true }
    }

    func extractIWork(_ url: URL, into c: inout LocalContent, policy: ExtractionPolicy) async {
        if let data = IWork.previewImage(url), policy.includeImages,
           let jpeg = ImageTools.jpeg(data: data, maxPixel: policy.maxImagePixel),
           let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            c.images.append(img)
            c.text = ImageTools.recognizeText(in: img)
        } else if let img = await ImageTools.quickLookThumbnail(of: url, maxPixel: 1024) {
            c.text = ImageTools.recognizeText(in: img)
            if policy.includeImages { c.images.append(img) }
        }
        c.hasStructure = true
    }

    func extractArchive(_ url: URL, into c: inout LocalContent) {
        guard url.pathExtension.lowercased() == "zip", let zip = try? ZipReader(url: url) else {
            c.hasStructure = false; c.unreadable = true; return
        }
        defer { zip.close() }
        let names = zip.entries.filter { !$0.isDirectory && !$0.name.hasPrefix("__MACOSX") }.map(\.name)
        c.metadata["entries"] = String(names.count)
        if zip.entries.contains(where: \.isEncrypted) { c.encrypted = true }
        c.text = "Archive contents:\n" + names.prefix(80).joined(separator: "\n")
        c.hasStructure = true
    }

    func extractAV(_ url: URL, type: UTType, size: Int64, into c: inout LocalContent, policy: ExtractionPolicy) async {
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
            c.metadata["duration"] = Self.formatDuration(duration.seconds)
        }
        if let common = try? await asset.load(.commonMetadata) {
            for item in common {
                guard let key = item.commonKey?.rawValue, let value = try? await item.load(.stringValue) else { continue }
                if ["title", "artist", "albumName", "creator", "description"].contains(key) {
                    c.metadata[key] = String(value.prefix(200))
                }
                if key == "creationDate", let d = try? await item.load(.dateValue) { c.metadataDate = d }
            }
        }
        if type.conforms(to: .movie), policy.includeImages {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: policy.maxImagePixel, height: policy.maxImagePixel)
            let seconds = (try? await asset.load(.duration).seconds) ?? 0
            let times = seconds > 3 ? [0.1, 0.5, 0.9].map { CMTime(seconds: seconds * $0, preferredTimescale: 600) }
                                    : [CMTime.zero]
            for t in times {
                if let r = try? await gen.image(at: t) { c.images.append(r.image) }
            }
        }
        if let mime = type.preferredMIMEType, GeminiMIME.isUploadable(mime) {
            c.upload = (url, mime)
        }
        c.hasStructure = !c.metadata.isEmpty
    }

    func extractUnit(_ item: DiscoveredItem, type: UTType, into c: inout LocalContent, policy: ExtractionPolicy) async {
        let fm = FileManager.default
        if item.unitKind == .package {
            if let img = await ImageTools.quickLookThumbnail(of: item.url, maxPixel: policy.maxImagePixel), policy.includeImages {
                c.images.append(img)
            }
        }
        let children = ((try? fm.contentsOfDirectory(atPath: item.url.path)) ?? []).filter { !$0.hasPrefix(".") || $0 == ".git" }
        var text = "\(item.unitKind?.displayName ?? "Folder") containing:\n" + children.sorted().prefix(60).joined(separator: "\n")
        for readme in ["README.md", "README", "README.txt", "readme.md"] {
            let u = item.url.appendingPathComponent(readme)
            if let h = try? FileHandle(forReadingFrom: u), let d = try? h.read(upToCount: 4000) {
                try? h.close()
                text += "\n\nREADME:\n" + String(decoding: d, as: UTF8.self)
                break
            }
        }
        c.text = text
        c.metadata["items"] = String(children.count)
        c.hasStructure = true
    }

    // MARK: - Helpers

    static func stripTags(_ s: String) -> String {
        var s = s
        for pattern in [#"<script[\s\S]*?</script>"#, #"<style[\s\S]*?</style>"#, #"<[^>]+>"#] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return s.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n\s*\n+"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func formatDuration(_ s: Double) -> String {
        let total = Int(s.rounded())
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// A date found in the first part of a document, within a plausible range.
    static func detectDate(in text: String) -> Date? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let head = String(text.prefix(1500))
        let now = Date()
        let minDate = Date(timeIntervalSince1970: 631_152_000) // 1990
        let matches = detector.matches(in: head, range: NSRange(head.startIndex..., in: head))
        return matches.compactMap(\.date).first { $0 > minDate && $0 < now.addingTimeInterval(86_400 * 366) }
    }
}

enum Sensitivity {
    static let terms = [
        "passport", "social security", "ssn", "tax return", "bank statement", "medical", "diagnosis",
        "prescription", "driver's license", "driving licence", "aadhaar", "pan card", "iban", "routing number",
        "account number", "date of birth", "insurance policy", "payslip", "salary slip", "w-2", "form 16",
    ]

    static func looksSensitive(name: String, text: String?) -> Bool {
        let hay = (name + " " + (text?.prefix(3000) ?? "")).lowercased()
        return terms.contains { hay.contains($0) }
    }
}

public enum GeminiMIME {
    static let audio: Set<String> = ["audio/wav", "audio/x-wav", "audio/mp3", "audio/mpeg", "audio/aiff", "audio/x-aiff",
                                     "audio/aac", "audio/ogg", "audio/flac", "audio/m4a", "audio/x-m4a", "audio/mp4",
                                     "audio/opus", "audio/webm"]
    static let video: Set<String> = ["video/mp4", "video/mpeg", "video/mov", "video/quicktime", "video/avi",
                                     "video/x-msvideo", "video/x-flv", "video/mpg", "video/webm", "video/wmv",
                                     "video/x-ms-wmv", "video/3gpp"]

    static func isUploadable(_ mime: String) -> Bool {
        audio.contains(mime) || video.contains(mime) || mime == "application/pdf"
    }

    /// Gemini's documented spelling for a few MIME types differs from UTType's.
    public static func normalize(_ mime: String) -> String {
        switch mime {
        case "audio/x-wav": "audio/wav"
        case "audio/x-aiff": "audio/aiff"
        case "audio/x-m4a", "audio/mp4": "audio/m4a"
        case "video/quicktime": "video/mov"
        case "video/x-msvideo": "video/avi"
        case "video/x-ms-wmv": "video/wmv"
        default: mime
        }
    }
}
