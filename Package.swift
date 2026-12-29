// swift-tools-version: 5.10
import PackageDescription

let packageDir = Context.packageDirectory
let mpvIncludeDirectory = Context.environment["LUMINO_INCLUDE_DIR"] ?? "\(packageDir)/.build/source-mpv-arm64/include"
let mpvLibraryDirectory = Context.environment["LUMINO_LINK_DIR"] ?? "\(packageDir)/.build/source-mpv-arm64"

let package = Package(
    name: "Lumino",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Lumino", targets: ["Lumino"])
    ],
    targets: [
        .systemLibrary(
            name: "CLibMPV",
            path: "Sources/CLibMPV"
        ),
        .executableTarget(
            name: "Lumino",
            dependencies: ["CLibMPV"],
            path: "Sources/Lumino",
            cSettings: [
                .unsafeFlags(["-I" + mpvIncludeDirectory])
            ],
            swiftSettings: [
                .unsafeFlags(["-I" + mpvIncludeDirectory])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L" + mpvLibraryDirectory,
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", mpvLibraryDirectory
                ]),
                .linkedLibrary("mpv"),
                .linkedFramework("AppKit"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Security"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit"),
                .linkedFramework("CryptoKit")
            ]
        )
    ]
)
