// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SGToolsCore", products: [.library(name: "SGToolsCore", targets: ["SGToolsCore"])], targets: [.target(name: "SGToolsCore", path: "Sources"), .testTarget(name: "SGToolsCoreTests", dependencies: ["SGToolsCore"], path: "Tests")])
