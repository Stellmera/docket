import AppKit
import QuartzCore

/// macOS 26+ 原生液态玻璃上的镜面光泽层：
/// - 左上角与底部的柔和受光（只在边缘，不洗白内容区）
/// - 一圈冷白偏青的折射亮边：顶部和底部最亮，两侧中段收敛
/// 只负责视觉，不接收事件；铺在玻璃之上、内容之下。
final class GlassSheenView: NSView {
    var cornerRadius: CGFloat = 16 {
        didSet { needsLayout = true }
    }

    private let cornerSheen = CAGradientLayer()
    private let topSheen = CAGradientLayer()
    private let leftSheen = CAGradientLayer()
    private let bottomSheen = CAGradientLayer()
    private let rimWide = CAGradientLayer()
    private let rimThin = CAGradientLayer()
    private let rimWideMask = CAShapeLayer()
    private let rimThinMask = CAShapeLayer()

    private let highlight = NSColor(srgbRed: 0.74, green: 0.96, blue: 1.0, alpha: 1)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        setupLayers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func makeRimLayer(alphaScale: CGFloat) -> CAGradientLayer {
        let layer = CAGradientLayer()
        // 顶部最亮，向两侧渐弱，底部再起一条亮边（对齐原生小组件的受光方式）。
        let stops: [(CGFloat, CGFloat)] = [(0.0, 0.62), (0.15, 0.16), (0.58, 0.04), (1.0, 0.34)]
        layer.colors = stops.map { highlight.withAlphaComponent($0.1 * alphaScale).cgColor }
        layer.locations = stops.map { NSNumber(value: Double($0.0)) }
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        return layer
    }

    private func configureMask(_ mask: CAShapeLayer, lineWidth: CGFloat) {
        mask.fillColor = NSColor.clear.cgColor
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = lineWidth
    }

    private func setupLayers() {
        // 左上角受光：柔和斜向高光，模拟原生玻璃对亮部的聚光。
        cornerSheen.colors = [
            highlight.withAlphaComponent(0.13).cgColor,
            highlight.withAlphaComponent(0.03).cgColor,
            highlight.withAlphaComponent(0.0).cgColor,
        ]
        cornerSheen.locations = [0, 0.48, 1]
        cornerSheen.startPoint = CGPoint(x: 0.05, y: 1.0)
        cornerSheen.endPoint = CGPoint(x: 1.0, y: 0.0)
        layer?.addSublayer(cornerSheen)

        // 顶部一条很淡的均匀柔光。
        topSheen.colors = [
            highlight.withAlphaComponent(0.06).cgColor,
            highlight.withAlphaComponent(0.0).cgColor,
        ]
        topSheen.startPoint = CGPoint(x: 0.5, y: 1)
        topSheen.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(topSheen)

        // 左侧柔光。
        leftSheen.colors = [
            highlight.withAlphaComponent(0.05).cgColor,
            highlight.withAlphaComponent(0.0).cgColor,
        ]
        leftSheen.startPoint = CGPoint(x: 0, y: 0.5)
        leftSheen.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(leftSheen)

        // 底部受光：原生电量卡片底缘有一层往上淡出的青色反光。
        bottomSheen.colors = [
            highlight.withAlphaComponent(0.07).cgColor,
            highlight.withAlphaComponent(0.015).cgColor,
            highlight.withAlphaComponent(0.0).cgColor,
        ]
        bottomSheen.locations = [0, 0.42, 1]
        bottomSheen.startPoint = CGPoint(x: 0.5, y: 0)
        bottomSheen.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(bottomSheen)

        // 宽而淡的内侧泛光 + 窄而亮的镜面线：避免一条硬白描边。
        rimWide.colors = makeRimLayer(alphaScale: 0.34).colors
        rimWide.locations = makeRimLayer(alphaScale: 0.34).locations
        rimWide.startPoint = CGPoint(x: 0.5, y: 1)
        rimWide.endPoint = CGPoint(x: 0.5, y: 0)
        configureMask(rimWideMask, lineWidth: 3.2)
        rimWide.mask = rimWideMask
        layer?.addSublayer(rimWide)

        rimThin.colors = makeRimLayer(alphaScale: 0.62).colors
        rimThin.locations = makeRimLayer(alphaScale: 0.62).locations
        rimThin.startPoint = CGPoint(x: 0.5, y: 1)
        rimThin.endPoint = CGPoint(x: 0.5, y: 0)
        configureMask(rimThinMask, lineWidth: 0.90)
        rimThin.mask = rimThinMask
        layer?.addSublayer(rimThin)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        let h = bounds.height
        let cornerW = min(w * 0.55, 180)
        let cornerH = min(h * 0.22, 90)
        cornerSheen.frame = CGRect(x: 0, y: h - cornerH, width: cornerW, height: cornerH)
        topSheen.frame = CGRect(x: 0, y: h - min(26, h * 0.08), width: w, height: min(26, h * 0.08))
        leftSheen.frame = CGRect(x: 0, y: 0, width: min(20, w * 0.055), height: h)
        let bottomH = min(26, h * 0.08)
        bottomSheen.frame = CGRect(x: 0, y: 0, width: w, height: bottomH)

        rimWide.frame = bounds
        rimWideMask.frame = bounds
        rimThin.frame = bounds
        rimThinMask.frame = bounds
        let wideInset: CGFloat = 1.65
        let wideRect = bounds.insetBy(dx: wideInset, dy: wideInset)
        let wideRadius = max(0, cornerRadius - wideInset)
        rimWideMask.path = CGPath(roundedRect: wideRect, cornerWidth: wideRadius, cornerHeight: wideRadius, transform: nil)
        let thinInset: CGFloat = 0.45
        let thinRect = bounds.insetBy(dx: thinInset, dy: thinInset)
        let thinRadius = max(0, cornerRadius - thinInset)
        rimThinMask.path = CGPath(roundedRect: thinRect, cornerWidth: thinRadius, cornerHeight: thinRadius, transform: nil)
        CATransaction.commit()
    }
}
