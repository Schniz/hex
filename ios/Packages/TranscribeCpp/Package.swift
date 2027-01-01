// swift-tools-version: 5.9
// transcribe.cpp v0.6.0 upstream release (desktop Hex links Anomaly's patched fork): the
// release xcframework, plus its Swift wrapper copied unchanged from bindings/swift. Upstream's
// bindings/swift/Package.swift is in a subdirectory, which SwiftPM can't depend on by URL.
import PackageDescription

let package = Package(
    name: "TranscribeCpp",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "TranscribeCpp", targets: ["TranscribeCpp"])],
    targets: [
        .binaryTarget(
            name: "CTranscribe",
            url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
            checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
        ),
        .target(
            name: "TranscribeCpp",
            dependencies: ["CTranscribe"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
            ]
        ),
    ]
)
