import AppKit

/// 顶栏品牌标记：按 `docs/brand.md` §2 的母版几何用矢量绘制四格斜窗，不依赖位图资源，
/// 24px 下依然清晰。
/// - 浅色主题：反白（玉青 `#0B7A63` 圆角方底 + 白色窗）——brand.md「浅底用反白」；
/// - 深色 / 玻璃：主标（白色圆角方底 + 玉青窗）——brand.md「深色界面用主标」。
final class BrandMarkView: NSView {
    var isDarkStyle: Bool = true {
        didSet { if oldValue != isDarkStyle { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

    override func draw(_ dirtyRect: NSRect) {
        let size = min(bounds.width, bounds.height)
        guard size > 0 else { return }
        let s = size / 1024
        let origin = NSPoint(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)

        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: origin.x + x * s, y: origin.y + y * s)
        }
        func quad(_ points: [NSPoint]) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: points[0])
            for p in points.dropFirst() { path.line(to: p) }
            path.close()
            return path
        }

        let bg: NSColor = isDarkStyle ? .white : DocketTheme.solid(0x0B7A63)
        let mark: NSColor = isDarkStyle ? DocketTheme.solid(0x0B7A63) : .white

        // 方底：1024 圆角 rx=288
        bg.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: origin.x, y: origin.y, width: size, height: size),
            xRadius: 288 * s,
            yRadius: 288 * s
        ).fill()

        // 外框 / 内框（透视梯形）
        let outer = quad([pt(286.7, 278.1), pt(737.3, 331.4), pt(737.3, 692.6), pt(286.7, 745.9)])
        let inner = quad([pt(358.9, 352.0), pt(665.1, 405.4), pt(665.1, 618.6), pt(358.9, 672.0)])
        mark.setFill()
        outer.fill()
        bg.setFill()
        inner.fill()

        // 窗棂：竖棂 x 482.8–541.2（上下随透视倾斜），横棂 y 482.8–541.2
        func topEdge(_ x: CGFloat) -> CGFloat {
            278.1 + (331.4 - 278.1) * (x - 286.7) / (737.3 - 286.7)
        }
        func bottomEdge(_ x: CGFloat) -> CGFloat {
            745.9 + (692.6 - 745.9) * (x - 286.7) / (737.3 - 286.7)
        }
        mark.setFill()
        quad([
            pt(482.8, topEdge(482.8)), pt(541.2, topEdge(541.2)),
            pt(541.2, bottomEdge(541.2)), pt(482.8, bottomEdge(482.8)),
        ]).fill()
        NSBezierPath(rect: NSRect(
            x: origin.x + 286.7 * s, y: origin.y + 482.8 * s,
            width: (737.3 - 286.7) * s, height: (541.2 - 482.8) * s
        )).fill()
    }

    /// 菜单栏状态图标：模板图（`isTemplate = true`，随系统菜单栏明dark 自动反色）。
    /// 母版几何与顶栏一致：实心圆角方底 → 镂空四格窗（内窗透明，窗棂与窗框保留实心）。
    static func statusBarImage(pointSize: CGFloat = 18) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let image = NSImage(size: size)
        image.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            image.unlockFocus()
            return image
        }
        // 翻成 y 向下，复用顶栏母版坐标（1024 画布）。
        ctx.translateBy(x: 0, y: pointSize)
        ctx.scaleBy(x: 1, y: -1)
        let s = pointSize / 1024

        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: y * s) }
        func quad(_ points: [NSPoint]) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: points[0])
            for p in points.dropFirst() { path.line(to: p) }
            path.close()
            return path
        }
        func topEdge(_ x: CGFloat) -> CGFloat {
            278.1 + (331.4 - 278.1) * (x - 286.7) / (737.3 - 286.7)
        }
        func bottomEdge(_ x: CGFloat) -> CGFloat {
            745.9 + (692.6 - 745.9) * (x - 286.7) / (737.3 - 286.7)
        }

        // 菜单栏里 18pt 很小：不做实心方底（会糊成一坨），改线性描边版 —— 圆角方框 + 窗框 + 窗棂。
        // 1) 圆角方框
        NSColor.black.setStroke()
        let inset: CGFloat = 60
        let frameRect = NSRect(x: inset * s, y: inset * s,
                               width: pointSize - 2 * inset * s, height: pointSize - 2 * inset * s)
        let square = NSBezierPath(roundedRect: frameRect, xRadius: 210 * s, yRadius: 210 * s)
        square.lineWidth = 100 * s
        square.stroke()

        // 2) 窗框（外窗 − 内窗，evenOdd 成环）
        let outer = quad([pt(286.7, 278.1), pt(737.3, 331.4), pt(737.3, 692.6), pt(286.7, 745.9)])
        let inner = quad([pt(358.9, 352.0), pt(665.1, 405.4), pt(665.1, 618.6), pt(358.9, 672.0)])
        let frame = NSBezierPath()
        frame.append(outer)
        frame.append(inner)
        frame.windingRule = .evenOdd
        NSColor.black.setFill()
        frame.fill()

        // 3) 窗棂：竖棂 + 横棂（夹在内窗里）
        quad([
            pt(482.8, topEdge(482.8) + 55), pt(541.2, topEdge(541.2) + 55),
            pt(541.2, bottomEdge(541.2) - 55), pt(482.8, bottomEdge(482.8) - 55),
        ]).fill()
        NSBezierPath(rect: NSRect(
            x: 358.9 * s, y: (482.8 + 20) * s,
            width: (665.1 - 358.9) * s, height: (541.2 - 482.8) * s
        )).fill()

        image.unlockFocus()
        image.isTemplate = true
        image.accessibilityDescription = "西窗 Docket"
        return image
    }
}