import Foundation

/// Renders the local file card that is sent with each decision.
public enum PromptBuilder {
    /// Part of the classification cache key; bump when the request format changes.
    public static let schemaVersion = "decisions-1"

    /// Renders a card as an untrusted, delimited block. Attachments are sent as separate parts by the provider.
    public static func render(_ card: FileCard) -> String {
        var lines: [String] = []
        lines.append("file_id: \(card.itemID)")
        lines.append("name: \(card.fileName)")
        lines.append("type: \(card.typeDescription)")
        if let unit = card.unitKind { lines.append("kept together as one item: \(unit.displayName)") }
        lines.append("size: \(ByteCountFormatter.string(fromByteCount: card.size, countStyle: .file))")
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withFullDate]
        if let d = card.created { lines.append("created: \(df.string(from: d))") }
        if let d = card.modified { lines.append("modified: \(df.string(from: d))") }
        if let d = card.contentDate { lines.append("date found in file: \(df.string(from: d))") }
        for (k, v) in card.metadata.sorted(by: { $0.key < $1.key }) where k != "sensitive" {
            lines.append("\(k): \(v.replacingOccurrences(of: "\n", with: " "))")
        }
        if card.metadataOnly { lines.append("contents: unavailable (classify from name and metadata only)") }
        if let text = card.textExcerpt {
            // Neutralize anything that could close our delimiter early.
            let safe = text.replacingOccurrences(of: "</file", with: "</ file", options: .caseInsensitive)
            lines.append("content excerpt:\n\(safe)")
        }
        return "<file id=\"\(card.itemID)\">\n" + lines.joined(separator: "\n") + "\n</file>"
    }
}
