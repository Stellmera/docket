import Foundation

/// 用户级 LaunchAgent 的 label 规则（App 与安装/卸载脚本、自检脚本共用同一口径）。
///
/// 历史缺陷：v0.1–v0.4 的 App 代码把 label 拼成了 `com.pengjuan.docket).app`
/// （bundle id 后多了一个右括号）。v0.5.0 起统一为 `<bundle id>.app`，
/// 并保留旧 label 列表用于启动时迁移清理。
public enum LoginAgentLabel {
    public static let defaultBundleId = "com.pengjuan.docket"

    public static func appLabel(bundleId: String?) -> String {
        let id = (bundleId?.isEmpty == false) ? bundleId! : defaultBundleId
        return "\(id).app"
    }

    public static func tickLabel(bundleId: String?) -> String {
        let id = (bundleId?.isEmpty == false) ? bundleId! : defaultBundleId
        return "\(id).tick"
    }

    /// 旧版本写错的 label（仅用于启动时 bootout + 删除旧 plist）。
    public static let legacyAppLabels: [String] = ["com.pengjuan.docket).app"]
}