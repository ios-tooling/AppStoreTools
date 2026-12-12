// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AppStoreTools",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [.library(name: "AppStoreTools", targets: ["AppStoreTools"])],
    dependencies: [
        .package(url: "https://github.com/ios-tooling/Convey.git", from: "3.4.7"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3")
    ],
    targets: [
        .target(name: "AppStoreTools", dependencies: [
            .product(name: "Convey", package: "Convey", condition: .when(platforms: [.iOS, .macOS])),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
        ]),
        .testTarget(name: "AppStoreToolsTests", dependencies: [
            "AppStoreTools",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
        ])
    ]
)
