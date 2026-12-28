import AppKit

// 西窗 Docket：菜单栏常驻的桌面任务卡。无 Dock 图标（accessory），
// 卡片本身是桌面层 NSPanel，菜单栏图标提供显隐与退出。
#if DEBUG
// 仅调试构建：离屏渲染走查截图（`swift run DocketApp --snapshot <目录>`），不影响正常启动。
if CommandLine.arguments.contains("--snapshot") {
    MainActor.assumeIsolated { _ = SnapshotRenderer.runIfRequested() }
    exit(0)
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
