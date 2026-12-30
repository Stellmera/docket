import AppKit
import QuartzCore

/// macOS 26+ 原生液态玻璃上的光泽层：顶部与左侧柔光带 + 一圈由亮到柔的折射亮边。
/// 只负责视觉，不接收事件；铺在玻璃之上、内容之下。
final class GlassSheenView: NSView {
    var cornerRadius: CGFloat = 16 {
        didSet { needsLayout = true }
    }

    private let topSheen = CAGradientLayer()
    private let leftSheen = CAGradientLayer()
    private let rimGlow = CAShapeLayer()
    private let rim = CAGradientLayer()
    private let rimMask = CAShapeLayer()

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

    private func setupLayers() {
        // 顶部柔光带：只在边缘一带提亮，不把整块玻璃洗白。
        topSheen.colors = [
            NSColor.white.withAlphaComponent(0.20).cgColor,
            NSColor.white.withAlphaComponent(0.05).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ]
        topSheen.locations = [0, 0.45, 1]
        topSheen.startPoint = CGPoint(x: 0.5, y: 1)
        topSheen.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(topSheen)

        // 左侧柔光带：与顶部交汇出左上角的光泽，模拟原生玻璃受光。
        leftSheen.colors = [
            NSColor.white.withAlphaComponent(0.14).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ]
        leftSheen.locations = [0, 1]
        leftSheen.startPoint = CGPoint(x: 0, y: 0.5)
        leftSheen.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(leftSheen)

        // 亮边内侧的一圈柔和泛光，让金属/玻璃边缘更有光泽而不是硬描边。
        rimGlow.fillColor = NSColor.clear.cgColor
        rimGlow.strokeColor = NSColor.white.withAlphaComponent(0.34).cgColor
        rimGlow.lineWidth = 2.2
        rimGlow.shadowColor = NSColor.white.cgColor
        rimGlow.shadowOpacity = 0.42
        rimGlow.shadowRadius = 4.5
        rimGlow.shadowOffset = .zero
        layer?.addSublayer(rimGlow)

        // 一圈高光描边：顶部最亮，向两侧和底部渐弱。
        rim.colors = [
            NSColor.white.withAlphaComponent(0.95).cgColor,
            NSColor.white.withAlphaComponent(0.48).cgColor,
            NSColor.white.withAlphaComponent(0.18).cgColor,
            NSColor.white.withAlphaComponent(0.34).cgColor,
        ]
        rim.locations = [0, 0.12, 0.58, 1]
        rim.startPoint = CGPoint(x: 0.5, y: 1)
        rim.endPoint = CGPoint(x: 0.5, y: 0)
        rimMask.fillColor = NSColor.clear.cgColor
        rimMask.strokeColor = NSColor.black.cgColor
        rimMask.lineWidth = 1.4
        rim.mask = rimMask
        layer?.addSublayer(rim)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        let h = bounds.height
        let topBand = min(52, h * 0.16)
        let leftBand = min(36, w * 0.10)
        topSheen.frame = CGRect(x: 0, y: h - topBand, width: w, height: topBand)
        leftSheen.frame = CGRect(x: 0, y: 0, width: leftBand, height: h)
        rim.frame = bounds
        rimMask.frame = bounds
        let inset: CGFloat = 0.625
        let ringRect = bounds.insetBy(dx: inset, dy: inset)
        let radius = max(0, cornerRadius - inset)
        let ringPath = CGPath(roundedRect: ringRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        rimMask.path = ringPath
        rimGlow.frame = bounds
        let glowInset: CGFloat = 1.1
        let glowRect = bounds.insetBy(dx: glowInset, dy: glowInset)
        let glowRadius = max(0, cornerRadius - glowInset)
        rimGlow.path = CGPath(roundedRect: glowRect, cornerWidth: glowRadius, cornerHeight: glowRadius, transform: nil)
        CATransaction.commit()
    }
}
