// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Docket",
    platforms: [.macOS(.v13)],
    targets: [
        // 共享数据层：App 与未来的 dk 命令行都只通过它读写，保证单一写入口。
        .target(
            name: "DocketCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // 桌面悬浮卡片 App（菜单栏常驻，无 Dock 图标）。
        .executableTarget(
            name: "DocketApp",
            dependencies: ["DocketCore"]
        ),
        // 命令行单一写入口：agent / 定时任务 / 脚本都通过它操作任务库。
        .executableTarget(
            name: "dk",
            dependencies: ["DocketCore"]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
