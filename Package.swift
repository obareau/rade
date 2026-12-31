// swift-tools-version:5.10
// Rade — tous les firmwares du FM-1 dans une app macOS native.
// L'émulateur est en Rust (moteur/) : build_app.sh le compile avant.
import PackageDescription

let package = Package(
    name: "Rade",
    platforms: [.macOS("12.3")],
    targets: [
        .target(name: "CRade", path: "Sources/CRade"),
        .executableTarget(name: "Rade", dependencies: ["CRade"], path: "Sources/Rade",
                          linkerSettings: [.unsafeFlags(["-Lmoteur/target/release", "-lrade"])]),
    ]
)
