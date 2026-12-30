import AppKit
import QuartzCore

/// 西窗 Docket 视觉令牌（唯一来源）。
/// 规范：`docs/DESIGN.md` v1.0；品牌色与字标：`docs/brand.md` V1.0。
/// 颜色角色随视图 appearance 自动切换浅色 / 深色；玻璃主题与深色同组（文字走浅色，材质在 macOS 26+ 用原生玻璃）。
enum DocketTheme {

    // MARK: - 颜色角色（§1.1）

    /// 画布（深色实底）；浅色 `#FCFCFC`，深色 `#0E211D`（深墨提亮）。
    static let canvas = dynamic(light: 0xFCFCFC, dark: 0x0E211D)
    /// 玻璃罩层（密集编辑面板用，偏实以保证表单对比）：叠在 `.hudWindow` 之上，压住亮壁纸并带品牌墨青感。
    static let glassTint = solid(0x0A1F1B, alpha: 0.55)
    /// 玻璃主题 1px 描边。
    static let glassBorder = solid(0xFFFFFF, alpha: 0.10)
    /// 主卡片玻璃罩层：比编辑面板轻，让系统 hudWindow 材质与壁纸虚化透出来，接近原生桌面小组件。
    static let glassCardTint = solid(0x0A1F1B, alpha: 0.30)
    /// 主卡片玻璃边缘描边：原生玻璃边缘有一圈更明确的高光。
    static let glassCardEdge = solid(0xFFFFFF, alpha: 0.16)
    /// macOS 26+ 原生液态玻璃的轻着色：只补足白字可读性，取壁纸同系的清透天蓝，避免旧墨青罩层压暗。
    static let nativeGlassTint = solid(0x164A7A, alpha: 0.40)
    /// 悬浮面（Toast 等）。
    static let surfaceRaised = dynamic(light: 0xFFFFFF, dark: 0x142A25)
    /// 内嵌面（输入框、悬停行）。
    static let surfaceInset = dynamic(light: 0x0F2621, lightAlpha: 0.05, dark: 0xEAF5F1, darkAlpha: 0.06)
    /// 玻璃主题编辑面板内的字段/文本区底色：比深色 surfaceInset 略沉，给半透明面板上的输入区立出层次；
    /// 只作用在字段容器上，不加深整块面板（面板仍与主卡同配方）。
    static let glassFieldInset = solid(0x0A1F1B, alpha: 0.38)
    /// 玻璃主题字段描边：比普通 border 略亮一档，透壁纸时仍能看清输入框边界。
    static let glassFieldBorder = solid(0xFFFFFF, alpha: 0.14)
    /// 1px 描边（输入框、悬浮面）。
    static let border = dynamic(light: 0x0F2621, lightAlpha: 0.08, dark: 0xEAF5F1, darkAlpha: 0.09)
    /// 1px 分隔线。
    static let separator = dynamic(light: 0x0F2621, lightAlpha: 0.09, dark: 0xEAF5F1, darkAlpha: 0.10)

    /// 正文（标题、输入文字）。
    static let textPrimary = dynamic(light: 0x0F2621, dark: 0xF4F8F6)
    /// 次文（日期、详情、已完成标题）。
    static let textSecondary = dynamic(light: 0x5F726D, dark: 0xA7B8B4)
    /// 三级（占位、时间、次要图标）。
    static let textTertiary = dynamic(light: 0x667873, dark: 0x7E918C)
    /// 禁用 / 空态提示。
    static let textDisabled = dynamic(light: 0x0F2621, lightAlpha: 0.38, dark: 0xF4F8F6, darkAlpha: 0.38)

    /// 品牌强调：执行中、焦点、选中、锁定态。浅色玉青 `#0B7A63`，深色玉青提亮 `#5FD3B8`。
    static let brand = dynamic(light: 0x0B7A63, dark: 0x5FD3B8)
    /// 品牌柔底（选中行底、标签底）。
    static let brandSoft = dynamic(light: 0xEAF5F1, dark: 0x0B7A63, darkAlpha: 0.22)
    /// 柔底上的品牌文字：浅色比 brand 再深半档（`#0A6B56`），在柔底上实测 5.48:1；深色同 brand。
    static let brandOnSoft = dynamic(light: 0x0A6B56, dark: 0x5FD3B8)
    /// 玻璃主题下的选中控件：选中压深玉青底 + 提亮玉青字；悬停轻压一层，移开恢复通透。
    static let glassSelectionFill = solid(0x06463C, alpha: 0.40)
    static let glassSelectionHoverFill = solid(0x0B7A63, alpha: 0.14)
    static let glassSelectionText = solid(0x8EEBD8)
    /// 玻璃窗口激活/移出时的整窗明暗：激活用压深罩层，失焦用明亮天蓝 tint 还原通透亮度（不叠白雾罩层）。
    static let glassActiveWash = solid(0x062A3A, alpha: 0.16)
    static let nativeGlassInactiveTint = solid(0x40CFFF, alpha: 0.17)
    /// 当前是否为玻璃主题（决定选中控件是否走深玉青方案）。
    static var usesGlassSelection: Bool {
        let raw = UserDefaults.standard.string(forKey: CardTheme.storageKey) ?? CardTheme.glass.rawValue
        return CardTheme(rawValue: raw) == .glass
    }

    /// P0 紧急 / 超时红。
    static let p0 = dynamic(light: 0xC62F35, dark: 0xFF6B6F)
    /// P1 重要 / 临近橙。
    static let p1 = dynamic(light: 0xAD5800, dark: 0xFFAA33)
    /// P2 常规蓝。
    static let p2 = dynamic(light: 0x3068D0, dark: 0x6B9FFF)
    /// P3 无优先级（石绿灰系，2026-12-27 由旧灰蓝调整）。
    static let p3 = dynamic(light: 0x5F726D, dark: 0x7A8C88)
    /// agent 执行中：与品牌同源，不再单独一套绿。
    static let running = brand
    /// agent 失联提示（心跳超时，仅提示不自动重派）。
    static let lost = dynamic(light: 0xB45309, dark: 0xFBBF24)

    /// Toast 浅色主题底（墨青 90%）与文字色。
    static let toastFillLight = solid(0x0F2621, alpha: 0.90)
    static let toastTextOnLight = solid(0xF4F8F6)
    /// Toast 深色/玻璃主题底与文字色。
    static let toastFillDark = solid(0xEAF5F1, alpha: 0.92)
    static let toastTextOnDark = solid(0x0F2621)

    static func priority(_ level: Int) -> NSColor {
        switch level {
        case 0: return p0
        case 1: return p1
        case 2: return p2
        default: return p3
        }
    }

    // MARK: - 形状（§1.3）

    /// 卡片圆角（brand.md 卡片圆角 16）。
    static let cardRadius: CGFloat = 16
    /// 输入框圆角。
    static let fieldRadius: CGFloat = 10
    /// Toast / 悬停行圆角。
    static let chipRadius: CGFloat = 8
    /// 图标按钮最小命中热区。
    static let hitTarget: CGFloat = 24
    /// 列表行左右内边距。
    static let rowLeading: CGFloat = 14
    static let rowTrailing: CGFloat = 12
    static let rowVertical: CGFloat = 8

    // MARK: - 排版（§1.4）

    /// 顶栏品牌字标「西窗」18pt：DingTalk JinBuTi，未装入时回退系统 semibold。
    static func brandWordmark(size: CGFloat = 18) -> NSFont {
        for name in ["DingTalkJinBuTi-Regular", "DingTalk JinBuTi", "DingTalkJinBuTi", "DingTalk JinBuTi Regular"] {
            if let font = NSFont(name: name, size: size) { return font }
        }
        return .systemFont(ofSize: size, weight: .semibold)
    }

    static let dateFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    /// 分组头/工具文字是列表里唯一的「粗」：Medium，起锚点作用。
    static let sectionFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    /// 任务标题是正文主层级：13.5pt Light，靠字号和对比度立住，不靠加粗压人。
    static let titleFont = NSFont.systemFont(ofSize: 13.5, weight: .light)
    /// 时间/状态退到 Regular：语义色已足够分层，再加 Medium 整行会发闷。
    static let dueFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let detailFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let inputFont = NSFont.systemFont(ofSize: 13)
    static let hintFont = NSFont.systemFont(ofSize: 11)
    static let emptyTitleFont = NSFont.systemFont(ofSize: 13)
    static let emptyHintFont = NSFont.systemFont(ofSize: 11)
    static let toastFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    // MARK: - 动效（§2）

    enum Motion {
        /// 按压反馈（按下当帧完成）。
        static let instant: CFTimeInterval = 0.10
        /// 悬停底色、图标淡入淡出、离场、勾选变色。
        static let quick: CFTimeInterval = 0.16
        /// 入场、整块淡入、主题切换。
        static let standard: CFTimeInterval = 0.20
        /// 面板 / 弹层类。
        static let panel: CFTimeInterval = 0.24
        /// 默认缓出曲线 cubic-bezier(0.23, 1, 0.32, 1)。
        static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        /// 屏内状态互换 cubic-bezier(0.77, 0, 0.175, 1)。
        static let easeInOut = CAMediaTimingFunction(controlPoints: 0.77, 0, 0.175, 1)
    }

    // MARK: - 环境可达性（§2.4）

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }

    // MARK: - 工具

    /// 固定色（不随 appearance 切换），用于明确的主题底色 / 罩层。
    static func solid(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbHex: hex, alpha: alpha)
    }

    /// 把动态色按指定 appearance 解析为 CGColor（用于直接写 layer 的场景）。
    static func cg(_ color: NSColor, appearance: NSAppearance?) -> CGColor {
        var resolved = color.cgColor
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.cgColor
            }
        }
        return resolved
    }

    private static func dynamic(
        light: UInt32, lightAlpha: CGFloat = 1,
        dark: UInt32, darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(srgbHex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        }
    }
}

extension NSColor {
    convenience init(srgbHex hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}