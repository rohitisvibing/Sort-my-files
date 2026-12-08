import Foundation

/// Recognizes folders whose internal structure matters and must move as one piece.
public enum LogicalUnitDetector {
    static let projectMarkers: Set<String> = [
        "Package.swift", "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "setup.py",
        "requirements.txt", "Gemfile", "pom.xml", "build.gradle", "build.gradle.kts", "CMakeLists.txt",
        "Makefile", "composer.json", "mix.exs", "Podfile", "pubspec.yaml", "deno.json", ".gitignore",
        "node_modules", "venv", ".venv", "Dockerfile", "tsconfig.json",
    ]
    static let projectExtensions: Set<String> = ["xcodeproj", "xcworkspace", "sln", "csproj", "uproject"]
    static let designExtensions: Set<String> = ["indd", "aep", "prproj", "blend", "c4d", "fla", "sketch", "psd", "ai", "fig", "xd"]
    static let webAssetFolders: Set<String> = ["css", "js", "assets", "images", "img", "static", "styles", "scripts", "fonts"]

    public static func detect(_ dir: URL) -> LogicalUnitKind? {
        let fm = FileManager.default
        if let values = try? dir.resourceValues(forKeys: [.isPackageKey]), values.isPackage == true {
            return .package
        }
        guard let children = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        let set = Set(children)
        if set.contains(".git") || set.contains(".hg") || set.contains(".svn") { return .gitRepository }
        if !set.isDisjoint(with: projectMarkers.subtracting([".gitignore"])) { return .softwareProject }
        if children.contains(where: { projectExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            return .softwareProject
        }
        let lower = Set(children.map { $0.lowercased() })
        if lower.contains("index.html") || lower.contains("index.htm") {
            if !lower.isDisjoint(with: webAssetFolders) { return .website }
        }
        let hasDesign = children.contains { designExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        if hasDesign && (lower.contains("links") || lower.contains("assets") || lower.contains("document fonts")) {
            return .designProject
        }
        return nil
    }
}
