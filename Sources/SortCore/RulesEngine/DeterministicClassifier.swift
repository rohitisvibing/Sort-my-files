import Foundation
import UniformTypeIdentifiers

/// Classification that needs no AI: by file type and by date. Also fills the
/// deterministic levels of combined hierarchies.
public enum DeterministicClassifier {
    public static func fileTypeFolder(typeIdentifier: String, unitKind: LogicalUnitKind?, fileName: String) -> String {
        if let unitKind {
            switch unitKind {
            case .gitRepository, .softwareProject: return "Code"
            case .website: return "Code"
            case .designProject: return "Design"
            case .package:
                let ext = (fileName as NSString).pathExtension.lowercased()
                if IWork.extensions.contains(ext) { return "Documents" }
                if ext == "app" { return "Applications" }
                return "Other"
            case .preservedFolder: return "Folders"
            }
        }
        let type = UTType(typeIdentifier) ?? .data
        let ext = (fileName as NSString).pathExtension.lowercased()
        if type.conforms(to: .image) { return "Images" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "Videos" }
        if type.conforms(to: .audio) { return "Audio" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) || type.conforms(to: .json)
            || ["swift", "py", "js", "ts", "tsx", "jsx", "go", "rs", "rb", "java", "kt", "c", "h", "cpp", "m", "sql", "sh", "yml", "yaml", "toml"].contains(ext) {
            return "Code"
        }
        if type.conforms(to: .archive) || type.conforms(to: .zip) || type.conforms(to: .diskImage)
            || ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "dmg", "iso"].contains(ext) {
            return "Archives"
        }
        if type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || OfficeText.isOffice(URL(fileURLWithPath: fileName))
            || IWork.extensions.contains(ext) || ["doc", "xls", "ppt", "rtf", "epub"].contains(ext) {
            return "Documents"
        }
        return "Other"
    }

    public static func date(for card: FileCard, source: DateSource) -> Date? {
        switch source {
        case .content: card.contentDate ?? card.created ?? card.modified
        case .created: card.created ?? card.modified
        case .modified: card.modified ?? card.created
        }
    }

    public static func dateComponents(_ date: Date?, granularity: DateGranularity, fyStartMonth: Int,
                                      customPattern: String, calendar: Calendar = .current) -> [String] {
        guard let date else { return ["Undated"] }
        let y = calendar.component(.year, from: date)
        let m = calendar.component(.month, from: date)
        switch granularity {
        case .year:
            return [String(y)]
        case .yearMonth:
            return [String(y), monthFolder(date, calendar: calendar)]
        case .financialYear:
            return [financialYear(year: y, month: m, startMonth: fyStartMonth)]
        case .custom:
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = Locale(identifier: "en_US_POSIX")
            return customPattern.split(separator: "/").map { part in
                f.dateFormat = String(part)
                return f.string(from: date)
            }.compactMap(PathGuard.sanitizeComponent)
        }
    }

    public static func monthFolder(_ date: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM MMMM"
        return f.string(from: date)
    }

    /// "FY 2026-27" for a year starting in April 2026; "FY 2026" when the FY is the calendar year.
    public static func financialYear(year: Int, month: Int, startMonth: Int) -> String {
        let start = min(max(startMonth, 1), 12)
        if start == 1 { return "FY \(year)" }
        let first = month >= start ? year : year - 1
        return String(format: "FY %d-%02d", first, (first + 1) % 100)
    }

    /// Value of one deterministic hierarchy level.
    public static func level(_ level: HierarchyLevel, card: FileCard, profile: ClassificationProfile,
                             calendar: Calendar = .current) -> [String] {
        let date = date(for: card, source: profile.dateSource)
        switch level {
        case .fileType:
            return [fileTypeFolder(typeIdentifier: card.typeIdentifier, unitKind: card.unitKind, fileName: card.fileName)]
        case .year:
            return dateComponents(date, granularity: .year, fyStartMonth: 1, customPattern: "", calendar: calendar)
        case .yearMonth:
            return dateComponents(date, granularity: .yearMonth, fyStartMonth: 1, customPattern: "", calendar: calendar)
        case .month:
            return date.map { [monthFolder($0, calendar: calendar)] } ?? ["Undated"]
        case .financialYear:
            return dateComponents(date, granularity: .financialYear, fyStartMonth: profile.financialYearStartMonth,
                                  customPattern: "", calendar: calendar)
        default:
            return []
        }
    }

    /// Full proposal for the fileType/date modes.
    public static func proposal(for card: FileCard, profile: ClassificationProfile, calendar: Calendar = .current) -> ClassificationProposal {
        let components: [String]
        let category: String
        let reason: String
        switch profile.mode {
        case .date:
            let d = date(for: card, source: profile.dateSource)
            components = dateComponents(d, granularity: profile.dateGranularity, fyStartMonth: profile.financialYearStartMonth,
                                        customPattern: profile.customDatePattern, calendar: calendar)
            category = components.first ?? "Undated"
            reason = d == nil ? "No reliable date found" : "Organized by \(profile.dateSource.title.lowercased())"
        default:
            let folder = fileTypeFolder(typeIdentifier: card.typeIdentifier, unitKind: card.unitKind, fileName: card.fileName)
            components = [folder]
            category = folder
            reason = "File type: \(card.typeDescription)"
        }
        return ClassificationProposal(fileID: card.itemID, originalName: card.fileName, description: card.typeDescription,
                                      category: category, destinationPath: components.joined(separator: "/"),
                                      confidence: 1, reasoningSummary: reason,
                                      requiresReview: components == ["Undated"])
    }
}
