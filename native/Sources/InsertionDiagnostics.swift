import AppKit
import ApplicationServices
import Carbon
import Foundation

/// Bounded, in-memory metadata. No transcript, input value, clipboard payload or credential is recorded.
@MainActor
enum InsertionDiagnostics {
    private static var current: [String: String] = [:]
    private static var recent: [[String: String]] = []

    static func begin(entry: String) {
        if !current.isEmpty, current["outcome"] == nil { finish("superseded") }
        current = ["time": ISO8601DateFormatter().string(from: Date()),
                   "appVersion": "\(AppMetadata.version) (\(AppMetadata.build))",
                   "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
                   "entry": entry,
                   "accessibility": String(AXIsProcessTrusted()),
                   "eventPosting": String(CGPreflightPostEventAccess()),
                   "secureInput": String(IsSecureEventInputEnabled())]
    }

    static func note(_ key: String, _ value: String) { current[key] = String(value.prefix(180)) }

    static var retainedTitle: String {
        if current["stage"] == "clipboard" { return "剪贴板暂不可用" }
        switch current["validation"] {
        case "accessibility-denied", "event-posting-denied": return "请检查输入权限"
        case "application-changed": return "应用已切换"
        case "window-changed", "focus-changed": return "输入焦点已变化"
        case "text-or-selection-changed": return "输入内容或光标已变化"
        case "physical-modifier-held": return "请先松开快捷键"
        case "auto-insert-off": return "自动填入已关闭"
        default: break
        }
        if let capture = current["capture"], capture != "ready" { return "未能确认输入位置" }
        return "未自动填入"
    }

    static func finish(_ outcome: String) {
        guard !current.isEmpty, current["outcome"] == nil else { return }
        current["outcome"] = outcome
        recent.append(current)
        if recent.count > 8 { recent.removeFirst(recent.count - 8) }
    }

    static func report() -> String {
        var attempts = recent
        if !current.isEmpty, current["outcome"] == nil { attempts.append(current) }
        let payload: [String: Any] = ["format": 1,
                                    "currentAccessibility": AXIsProcessTrusted(),
                                    "currentEventPosting": CGPreflightPostEventAccess(),
                                    "attempts": attempts]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return "无法生成诊断信息。"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
