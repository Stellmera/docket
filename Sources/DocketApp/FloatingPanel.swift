import AppKit

/// 卡片尺寸的默认值、上下限与持久化。
enum PanelGeometry {
    static let sizeKey = "Docket.panelSize.v1"
    static let defaultSize = NSSize(width: 340, height: 440)
    static let minSize = NSSize(width: 300, height: 320)
    static let maxSize = NSSize(width: 520, height: 860)

    static func savedSize() -> NSSize {
        guard let text = UserDefaults.standard.string(forKey: sizeKey) else {
            return defaultSize
        }
        let size = NSSizeFromString(text)
        guard size.width >= minSize.width, size.height >= minSize.height,
              size.width <= maxSize.width, size.height <= maxSize.height else {
            return defaultSize
        }
        return size
    }

    static func save(_ size: NSSize) {
        UserDefaults.standard.set(NSStringFromSize(size), forKey: sizeKey)
    }
}

/// 无边框桌面卡片面板。
/// - 常态固定在桌面图标层之上、普通窗口之下（置底，不压任何工作窗口）；
/// - 全局快捷键 / 菜单栏唤起时由 AppDelegate 临时提升到 .floating 并聚焦输入；
/// - canJoinAllSpaces + stationary：切换 Space 时常驻；
/// - styleMask 含 .resizable：即使无边框，系统也提供边缘/四角 resize 热区，
///   避免只依赖右下角自定义手柄时事件被背景拖动或输入区吞掉。
final class FloatingPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: PanelGeometry.defaultSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .stationary]
        animationBehavior = .utilityWindow
        minSize = PanelGeometry.minSize
        maxSize = PanelGeometry.maxSize
        delegate = self
    }

    // 无边框窗口默认不能成为 key，会导致输入框无法编辑，这里显式放开。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

extension FloatingPanel: NSWindowDelegate {
    /// 系统边缘 resize / 自定义手柄拖拽后，让 contentViewController 的
    /// preferredContentSize 与窗口尺寸保持一致，避免 AppKit 用旧尺寸把 setFrame 弹回。
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let vc = window.contentViewController,
              vc.preferredContentSize != window.frame.size else { return }
        vc.preferredContentSize = window.frame.size
    }

    /// 系统边缘 resize 结束后持久化尺寸（自定义手柄的 mouseUp 也会存一次，重复写入无害）。
    func windowDidEndLiveResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow,
           let vc = window.contentViewController,
           vc.preferredContentSize != window.frame.size {
            vc.preferredContentSize = window.frame.size
        }
        PanelGeometry.save(frame.size)
    }
}
