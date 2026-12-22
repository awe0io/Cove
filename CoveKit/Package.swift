// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CoveKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "CoveKit", targets: ["CoveKit"])],
    targets: [
        // 只用 Foundation，单元测试要能在 Linux 上跑。钥匙串、SQLite、后台传输放在 App 里。
        .target(name: "CoveKit"),
        .testTarget(name: "CoveKitTests", dependencies: ["CoveKit"]),
    ]
)
