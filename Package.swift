// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sort",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Sort", targets: ["Sort"]),
        .library(name: "SortCore", targets: ["SortCore"]),
    ],
    targets: [
        .target(
            name: "SortCore",
            path: "Sources/SortCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Sort",
            dependencies: ["SortCore"],
            path: "Sources/Sort"
        ),
        // Developer tool: compares classification approaches on a labelled file set.
        .executableTarget(
            name: "sort-eval",
            dependencies: ["SortCore"],
            path: "Tools/SortEval"
        ),
        .testTarget(
            name: "SortCoreTests",
            dependencies: ["SortCore"],
            path: "Tests/SortCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
