// swift-tools-version: 6.2
import PackageDescription

// The build script stages this manifest beside the pinned FluidAudio source.
let package = Package(
    name: "MimoParakeet",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "mimo-parakeet", targets: ["MimoParakeet"])],
    dependencies: [.package(path: "FluidAudio", traits: [])],
    targets: [
        .executableTarget(
            name: "MimoParakeet",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources"
        )
    ]
)
