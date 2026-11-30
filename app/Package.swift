// swift-tools-version:5.10
import PackageDescription

let coreLib = "\(Context.packageDirectory)/../core/target/release"

let package = Package(
    name: "Leviathan",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CLeviathan", path: "Sources/CLeviathan"),
        .executableTarget(
            name: "Leviathan",
            dependencies: ["CLeviathan"],
            path: "Sources/Leviathan",
            linkerSettings: [
                .unsafeFlags(["-L\(coreLib)"]),
                .linkedLibrary("leviathan_core"),
                .linkedLibrary("iconv"),
                .linkedLibrary("z"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
    ]
)
