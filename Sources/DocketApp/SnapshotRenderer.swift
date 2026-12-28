#if DEBUG
import AppKit
import DocketCore

/// 仅 DEBUG 构建：把卡片在浅色 / 深色 / 玻璃三种主题、不同宽度下离屏渲染成 PNG，用于走查留证。
/// 用法：`swift run DocketApp --snapshot <输出目录>`（release 构建不含本文件内容）。
@MainActor
enum SnapshotRenderer {

    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count else { return false }
        run(outputDir: args[idx + 1])
        return true
    }

    private static func run(outputDir: String) {
        let dir = URL(fileURLWithPath: outputDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("snapshot-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(at: dbURL.appendingPathExtension("wal"))
            try? FileManager.default.removeItem(at: dbURL.appendingPathExtension("shm"))
        }
        _ = NSApplication.shared

        guard let store = try? TaskStore(dbURL: dbURL) else {
            print("snapshot: 无法创建临时任务库")
            return
        }
        seed(store)

        let defaults = UserDefaults.standard
        let originalTheme = defaults.string(forKey: CardTheme.storageKey)
        let originalExpanded = defaults.object(forKey: CardViewController.completedExpandedKey)
        let originalSort = defaults.string(forKey: "Docket.sort.v1")
        defer {
            if let originalTheme { defaults.set(originalTheme, forKey: CardTheme.storageKey) } else { defaults.removeObject(forKey: CardTheme.storageKey) }
            if let originalExpanded { defaults.set(originalExpanded, forKey: CardViewController.completedExpandedKey) } else { defaults.removeObject(forKey: CardViewController.completedExpandedKey) }
            if let originalSort { defaults.set(originalSort, forKey: "Docket.sort.v1") } else { defaults.removeObject(forKey: "Docket.sort.v1") }
        }
        defaults.set(true, forKey: CardViewController.completedExpandedKey)

        let cases: [(theme: CardTheme, width: CGFloat, height: CGFloat, name: String)] = [
            (theme: .light, width: 340, height: 520, name: "light-340"),
            (theme: .dark, width: 340, height: 520, name: "dark-340"),
            (theme: .glass, width: 340, height: 520, name: "glass-340"),
            (theme: .light, width: 300, height: 440, name: "light-300-narrow"),
            (theme: .dark, width: 520, height: 440, name: "dark-520-wide"),
        ]

        for item in cases {
            defaults.set(item.theme.rawValue, forKey: CardTheme.storageKey)
            let viewModel = CardViewModel(store: store)
            let vc = CardViewController(viewModel: viewModel)
            vc.view.frame = NSRect(x: 0, y: 0, width: item.width, height: item.height)

            // 合成舞台：玻璃主题需要一层底图才能看出材质（离屏环境没有桌面壁纸）。
            let stage = NSView(frame: NSRect(x: 0, y: 0, width: item.width, height: item.height))
            stage.wantsLayer = true
            stage.layer?.backgroundColor = item.theme == .light
                ? NSColor(srgbRed: 0.90, green: 0.92, blue: 0.91, alpha: 1).cgColor
                : NSColor(srgbRed: 0.24, green: 0.30, blue: 0.32, alpha: 1).cgColor
            // 放进离屏窗口里排版（真实窗口才能拿到稳定的字体度量与约束结果）。
            let w = NSWindow(
                contentRect: NSRect(x: -6000, y: -6000, width: item.width, height: item.height),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            w.appearance = item.theme.appearance
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = stage
            w.setFrameOrigin(NSPoint(x: -6000, y: -6000))
            w.orderFrontRegardless()
            stage.addSubview(vc.view)
            vc.view.frame = stage.bounds
            vc.view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            vc.view.layoutSubtreeIfNeeded()

            let bounds = stage.bounds
            guard let rep = stage.bitmapImageRepForCachingDisplay(in: bounds) else { continue }
            stage.cacheDisplay(in: bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                let out = dir.appendingPathComponent("docket-\(item.name).png")
                try? png.write(to: out)
                print("snapshot: \(out.path)")
            }
        }

        // 菜单栏状态图标预览：左浅底（黑图）/ 右深底（白图），各按 18pt 放大 3 倍展示。
        let icon = BrandMarkView.statusBarImage(pointSize: 18)
        let preview = NSImage(size: NSSize(width: 240, height: 80))
        preview.lockFocus()
        NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 120, height: 80).fill()
        NSColor(srgbRed: 0.10, green: 0.12, blue: 0.14, alpha: 1).setFill()
        NSRect(x: 120, y: 0, width: 120, height: 80).fill()
        func tinted(_ img: NSImage, _ color: NSColor) -> NSImage {
            let out = NSImage(size: img.size)
            out.lockFocus()
            img.draw(in: NSRect(origin: .zero, size: img.size))
            color.set()
            NSRect(origin: .zero, size: img.size).fill(using: .sourceAtop)
            out.unlockFocus()
            return out
        }
        let darkIcon = tinted(icon, .black)
        let lightIcon = tinted(icon, .white)
        darkIcon.draw(in: NSRect(x: 33, y: 13, width: 54, height: 54))
        lightIcon.draw(in: NSRect(x: 153, y: 13, width: 54, height: 54))
        preview.unlockFocus()
        if let tiff = preview.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let out = dir.appendingPathComponent("status-icon-preview.png")
            try? png.write(to: out)
            print("snapshot: \(out.path)")
        }
    }

    private static func seed(_ store: TaskStore) {
        let now = Date()
        do {
            _ = try store.add(title: "提交季度复盘给运营中心", dueAt: now.addingTimeInterval(2 * 3600), priority: 0)
            _ = try store.add(title: "和设计师确认首页改版稿并同步前端", dueAt: now.addingTimeInterval(12 * 60), priority: 1)
            let agentTask = try store.add(
                title: "给 agent 派发：整理用户反馈里提到的长文本样例，方便复现",
                note: "含中英文混排与 40 字以上标题",
                kind: .agent,
                dueAt: now.addingTimeInterval(86400),
                priority: 2,
                assignee: "trae"
            )
            _ = try store.claim(id: agentTask.id, by: "trae")
            _ = try store.progress(id: agentTask.id, agent: "trae", note: "已收集 12 条，正在归类", pct: 40)
            _ = try store.add(title: "预约体检", dueAt: now.addingTimeInterval(3 * 86400), priority: 3)
            _ = try store.add(
                title: "检查通州优选的新春活动方案",
                kind: .agent,
                dueAt: now.addingTimeInterval(4 * 3600),
                prompt: "找到通州优选新春活动方案相关材料，审阅其完整性、可行性与新春主题契合度，输出检查结论：是否齐备、问题与待补充项、下一步建议。",
                priority: 1,
                assignee: "trae"
            )
            let done = try store.add(title: "买咖啡豆", priority: 2)
            _ = try store.setDone(done.id, done: true, by: "manual")
        } catch {
            print("snapshot: seed 失败 \(error)")
        }
    }
}
#endif