// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "GitLite",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GitLite", targets: ["GitLite"])
    ],
    targets: [
        .executableTarget(
            name: "GitLite",
            path: "Sources/GitLite"
        )
    ],
    swiftLanguageVersions: [.v5]
)
