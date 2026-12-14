// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MSnip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MSnipCore", targets: ["MSnipCore"]),
        .executable(name: "MSnip", targets: ["MSnip"])
    ],
    targets: [
        .target(
            name: "MSnipCore",
            path: "Sources/MSnipCore",
            // 调试构建也优化编译核心库：长截图拼接等像素算法不优化时慢约 40 倍，单测要两分多钟，优化后约 10 秒。
            // 断言照常生效；不开整模块优化，改一个文件只重编这一个。应用与界面代码仍按调试编译，发布包由 bundle.sh 另指定 -Osize
            swiftSettings: [.unsafeFlags(["-O", "-assert-config", "Debug", "-no-whole-module-optimization"], .when(configuration: .debug))],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Security"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .executableTarget(
            name: "MSnip",
            dependencies: ["MSnipCore"],
            path: "Sources/MSnip",
            linkerSettings: [
                .linkedFramework("Quartz"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Vision"),
                .linkedFramework("VisionKit"),
                .linkedFramework("WebKit")
            ]
        ),
        // 离线回放工具，网页素材与基准图保存在仓库外，不随 App 打包。
        .executableTarget(name: "Replay", dependencies: ["MSnipCore"], path: "scripts/longshot-replay",
                          exclude: ["compare-historical.py"]),
        .executableTarget(
            name: "MSnipTests",
            dependencies: ["MSnipCore"],
            path: "Sources/MSnipTests"
        )
    ]
)
