import AppKit
import ApplicationServices
import Carbon
import Foundation

struct TextTargetSnapshot: Equatable {
    let value: String
    let location: Int
    let length: Int

    func replacing(with text: String) -> (value: String, caret: Int)? {
        let units = Array(value.utf16)
        func splitsSurrogate(_ offset: Int) -> Bool {
            guard offset > 0, offset < units.count else { return false }
            return (0xD800...0xDBFF).contains(units[offset - 1]) && (0xDC00...0xDFFF).contains(units[offset])
        }
        guard location >= 0, length >= 0, location <= units.count, length <= units.count - location,
              !splitsSurrogate(location), !splitsSurrogate(location + length),
              let range = Range(NSRange(location: location, length: length), in: value) else { return nil }
        return (value.replacingCharacters(in: range, with: text), location + text.utf16.count)
    }
}

/// One capture can authorize at most one attempted write.
struct InsertionTicket {
    private(set) var consumed = false
    mutating func consume() -> Bool {
        guard !consumed else { return false }
        consumed = true
        return true
    }
}

enum InsertionSafety {
    static func changesValue(original: String, expected: String) -> Bool {
        original != expected
    }

    static func permits(original: TextTargetSnapshot, current: TextTargetSnapshot,
                        sameProcess: Bool, sameWindow: Bool, sameElement: Bool,
                        sameRole: Bool, applicationChanged: Bool, secure: Bool) -> Bool {
        !secure && !applicationChanged && sameProcess && sameWindow && sameElement && sameRole && original == current
    }
}

enum InsertionOutcome {
    case inserted(String?)
    case retained(String)
    case uncertain(String)
}

@MainActor
final class CapturedTextTarget {
    let processID: pid_t
    let applicationName: String
    private let application: AXUIElement
    private let window: AXUIElement
    private let element: AXUIElement
    private let role: String
    private let original: TextTargetSnapshot
    private var ticket = InsertionTicket()

    private init(processID: pid_t, applicationName: String, application: AXUIElement, window: AXUIElement,
                 element: AXUIElement, role: String, original: TextTargetSnapshot) {
        self.processID = processID
        self.applicationName = applicationName
        self.application = application
        self.window = window
        self.element = element
        self.role = role
        self.original = original
    }

    static func capture() -> Result<CapturedTextTarget, CaptureFailure> {
        InsertionDiagnostics.note("stage", "capture")
        guard AXIsProcessTrusted() else {
            InsertionDiagnostics.note("capture", "accessibility-denied"); return .failure(.permission)
        }
        guard !IsSecureEventInputEnabled() else {
            InsertionDiagnostics.note("capture", "secure-input"); return .failure(.secure)
        }
        guard let focusedPID = focusedProcessID(), let front = NSRunningApplication(processIdentifier: focusedPID), !front.isTerminated,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            InsertionDiagnostics.note("capture", "no-external-application"); return .failure(.focus)
        }
        InsertionDiagnostics.note("targetApp", front.bundleIdentifier ?? "unknown")
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = elementValue(app, kAXFocusedWindowAttribute) else {
            InsertionDiagnostics.note("capture", "focused-window-unavailable"); return .failure(.unsupported)
        }
        guard let field = elementValue(app, kAXFocusedUIElementAttribute),
              let role = stringValue(field, kAXRoleAttribute) else {
            InsertionDiagnostics.note("capture", "focused-element-unavailable"); return .failure(.unsupported)
        }
        InsertionDiagnostics.note("targetRole", role)
        guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole else {
            InsertionDiagnostics.note("capture", "unsupported-focused-role"); return .failure(.unsupported)
        }
        AXUIElementSetMessagingTimeout(field, 0.5)
        let subrole = stringValue(field, kAXSubroleAttribute) ?? ""
        guard subrole != kAXSecureTextFieldSubrole, !subrole.lowercased().contains("secure") else {
            InsertionDiagnostics.note("capture", "secure-field"); return .failure(.secure)
        }
        guard let snapshot = textSnapshot(field), snapshot.value.utf16.count <= 65_536,
              snapshot.replacing(with: "") != nil else {
            InsertionDiagnostics.note("capture", "text-or-selection-unavailable"); return .failure(.unsupported)
        }
        if let ranges = attribute(field, kAXSelectedTextRangesAttribute) as? [Any], ranges.count > 1 {
            InsertionDiagnostics.note("capture", "multiple-selections"); return .failure(.unsupported)
        }
        InsertionDiagnostics.note("capture", "ready")
        return .success(CapturedTextTarget(processID: front.processIdentifier,
                                           applicationName: front.localizedName ?? "原应用", application: app,
                                           window: window, element: field, role: role,
                                           original: snapshot))
    }

    func insert(_ text: String, applicationChanged: Bool) async -> InsertionOutcome {
        InsertionDiagnostics.note("stage", "preflight")
        guard ticket.consume() else { return .retained("本次结果已经处理，未重复写入。") }
        guard !text.isEmpty else { return .retained("没有可填入的文字。") }
        guard let expected = original.replacing(with: text) else { return .retained("原选区无法确认，未自动填入。") }
        if let reason = validationFailure(applicationChanged: applicationChanged) { return .retained(reason) }
        // If the replacement equals the selection, an unchanged readback cannot
        // prove the paste event was consumed. Do not post it or touch clipboard.
        guard InsertionSafety.changesValue(original: original.value, expected: expected.value) else {
            return .retained("识别文字与当前选区相同，未自动填入。")
        }
        guard CGPreflightPostEventAccess() else {
            InsertionDiagnostics.note("validation", "event-posting-denied")
            return .retained("系统尚未允许随言发送粘贴按键，请检查辅助功能权限。")
        }
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        for _ in 0..<8 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return .retained("本次填入已取消。") }
        }
        guard CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty else {
            InsertionDiagnostics.note("validation", "physical-modifier-held")
            return .retained("快捷键或修饰键仍被按住，文字未自动填入。请松开按键后重试。")
        }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return .retained("无法准备粘贴操作，未自动填入。")
        }
        source.localEventsSuppressionInterval = 0
        keyDown.flags = .maskCommand
        keyUp.flags = []
        let transaction: PasteboardTransaction
        switch PasteboardTransaction.begin(.general, text: text) {
        case .success(let value): transaction = value
        case .failure(let failure):
            InsertionDiagnostics.note("stage", "clipboard")
            InsertionDiagnostics.note("clipboard", "backup-or-update-rejected")
            return .retained(failure.message)
        }
        let changedTarget = validationFailure(applicationChanged: applicationChanged)
        guard !Task.isCancelled, transaction.isOwned, changedTarget == nil else {
            let restoration = transaction.restoreIfOwned()
            let note = restoration == .failed ? "原剪贴板可能未恢复，请检查。" : ""
            return .retained("\(changedTarget ?? "操作已取消或剪贴板已变化，未自动填入。")\(note)")
        }
        // A single paste attempt only. Never fall back to another write after it.
        InsertionDiagnostics.note("stage", "dispatch")
        InsertionDiagnostics.note("transport", "session-command-v")
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)

        // Do not restore before the target has consumed the paste: a delayed
        // target could otherwise paste the user's old clipboard contents.
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        for attempt in 0..<25 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { continuation.resume() }
            }
            // Give the target at least 300 ms before restoring even if a
            // coincidental external edit makes the value match immediately.
            guard attempt >= 2 else { continue }
            let wholeValue = Self.textValue(element)
            var confirmed = InsertionReadback.matchesWholeValue(original: original.value, expected: expected.value,
                                                                observed: wholeValue)
            var method = "whole-value"
            if !confirmed, wholeValue.map({ InsertionReadback.sameText($0, original.value) }) != true,
               attempt % 3 == 2, let selected = Self.selectionRange(element),
               let insertedRange = Self.stringForRange(element, location: original.location, length: text.utf16.count) {
                confirmed = InsertionReadback.matchesInsertedRange(original: original.value, expected: expected.value,
                                                                   location: original.location, inserted: text,
                                                                   observedRange: insertedRange, caret: selected.location,
                                                                   selectionLength: selected.length, expectedCaret: expected.caret)
                method = "inserted-range-and-caret"
            }
            if confirmed {
                InsertionDiagnostics.note("readback", "confirmed-\(method)")
                switch transaction.restoreIfOwned() {
                case .restored: return .inserted(nil)
                case .changed: return .inserted("剪贴板已被其他操作更新，未覆盖最新内容。")
                case .failed: return .inserted("原剪贴板未能完整恢复，请检查。")
                }
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        InsertionDiagnostics.note("readback", "unconfirmed")
        let clipboardNote = transaction.isOwned
            ? "为避免延迟粘贴错误，听写文字暂留剪贴板，原剪贴板未恢复。"
            : "剪贴板已被其他操作更新，未覆盖最新内容。"
        return .uncertain("已尝试粘贴，但无法确认结果；请先检查原输入框，避免重复粘贴。\(clipboardNote)")
    }

    private func validationFailure(applicationChanged: Bool) -> String? {
        guard AXIsProcessTrusted() else {
            InsertionDiagnostics.note("validation", "accessibility-denied"); return "辅助功能权限已失效，请重新检查权限。"
        }
        guard !IsSecureEventInputEnabled() else {
            InsertionDiagnostics.note("validation", "secure-input"); return "检测到系统安全输入，未自动填入。"
        }
        guard !applicationChanged, Self.focusedProcessID() == processID,
              let front = NSRunningApplication(processIdentifier: processID), !front.isTerminated else {
            InsertionDiagnostics.note("validation", "application-changed")
            return "听写期间切换了应用，文字未自动填入 \(applicationName)。"
        }
        guard let currentWindow = Self.elementValue(application, kAXFocusedWindowAttribute),
              CFEqual(window, currentWindow) else {
            InsertionDiagnostics.note("validation", "window-changed"); return "\(applicationName) 的窗口已变化，未自动填入。"
        }
        guard let currentElement = Self.elementValue(application, kAXFocusedUIElementAttribute),
              CFEqual(element, currentElement) else {
            InsertionDiagnostics.note("validation", "focus-changed"); return "\(applicationName) 的输入焦点已变化，未自动填入。"
        }
        guard
              let currentRole = Self.stringValue(element, kAXRoleAttribute),
              currentRole == role, let current = Self.textSnapshot(element) else {
            InsertionDiagnostics.note("validation", "text-or-selection-unavailable")
            return "无法读取 \(applicationName) 的原输入位置，未自动填入。"
        }
        let subrole = Self.stringValue(element, kAXSubroleAttribute) ?? ""
        let secure = subrole == kAXSecureTextFieldSubrole || subrole.lowercased().contains("secure")
        if let ranges = Self.attribute(element, kAXSelectedTextRangesAttribute) as? [Any], ranges.count > 1 {
            return "原输入框存在多个选区，未自动填入。"
        }
        guard !secure else { return "安全输入框不会自动填入。" }
        guard current == original else {
            InsertionDiagnostics.note("validation", "text-or-selection-changed")
            return "原输入框的文字或光标位置已变化，未自动填入。"
        }
        InsertionDiagnostics.note("validation", "unchanged")
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if status != .success { InsertionDiagnostics.note("ax:\(name)", String(status.rawValue)) }
        return status == .success ? value : nil
    }

    private static func focusedProcessID() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        guard let app = elementValue(system, kAXFocusedApplicationAttribute) else {
            InsertionDiagnostics.note("focusSource", "workspace-fallback")
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success, pid > 0 else {
            InsertionDiagnostics.note("focusSource", "workspace-fallback")
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        InsertionDiagnostics.note("focusSource", "system-accessibility")
        return pid
    }

    private static func stringValue(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func elementValue(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func textValue(_ element: AXUIElement) -> String? {
        let raw = attribute(element, kAXValueAttribute)
        if let value = raw as? String {
            InsertionDiagnostics.note("textReader", "value")
            return value
        }
        if let value = raw as? NSAttributedString {
            InsertionDiagnostics.note("textReader", "attributed-value")
            return value.string
        }
        guard let count = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue,
              count >= 0, count <= 65_536,
              let value = stringForRange(element, location: 0, length: count) else { return nil }
            InsertionDiagnostics.note("textReader", "string-for-range")
        return value
    }

    private static func stringForRange(_ element: AXUIElement, location: Int, length: Int) -> String? {
        guard location >= 0, length >= 0, length <= 65_536 else { return nil }
        var range = CFRange(location: location, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &value) == .success else { return nil }
        return value as? String
    }

    private static func selectionRange(_ element: AXUIElement) -> CFRange? {
        let ranges = attribute(element, kAXSelectedTextRangesAttribute) as? [Any]
        guard ranges?.count ?? 0 <= 1 else { return nil }
        guard let raw = attribute(element, kAXSelectedTextRangeAttribute) ?? (ranges?.first as CFTypeRef?),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    private static func textSnapshot(_ element: AXUIElement) -> TextTargetSnapshot? {
        guard let text = textValue(element), let range = selectionRange(element) else { return nil }
        return TextTargetSnapshot(value: text, location: range.location, length: range.length)
    }

    #if SPEAKORALLY_DEVELOPMENT
    static func runSyntheticProbe() async -> Bool {
        InsertionDiagnostics.begin(entry: "synthetic-fixture")
        let permitted = ["com.apple.TextEdit", "com.google.Chrome"]
        func fixtureIsActive() -> Bool {
            guard let pid = focusedProcessID(), let front = NSRunningApplication(processIdentifier: pid),
                  let id = front.bundleIdentifier, permitted.contains(id) else { return false }
            InsertionDiagnostics.note("probeForegroundApp", id)
            let app = AXUIElementCreateApplication(front.processIdentifier)
            guard let window = Self.elementValue(app, kAXFocusedWindowAttribute),
                  let title = Self.stringValue(window, kAXTitleAttribute) else { return false }
            let matches = (id == "com.apple.TextEdit" && title.contains("insertion-check.txt")) ||
                          (id == "com.google.Chrome" && title.contains("SpeakOrally input probe 7498e0a6"))
            InsertionDiagnostics.note("probeWindowMatches", String(matches))
            return matches
        }
        for _ in 0..<150 {
            if fixtureIsActive() { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard fixtureIsActive(), let pid = focusedProcessID(),
              let frontID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else {
            print("FAIL the dedicated fixture window is not active; no insertion attempted")
            InsertionDiagnostics.finish("fixture-not-active")
            print(InsertionDiagnostics.report())
            return false
        }
        let target: CapturedTextTarget
        switch capture() {
        case .success(let captured): target = captured
        case .failure(let failure):
            InsertionDiagnostics.finish("capture-rejected")
            print("FAIL target capture: \(failure.message)")
            print(InsertionDiagnostics.report())
            return false
        }
        guard target.original.value.trimmingCharacters(in: .whitespacesAndNewlines) == "SpeakOrally input probe 7498e0a6:" else {
            print("FAIL active document does not match the synthetic sentinel; no insertion attempted")
            return false
        }
        let title = Self.stringValue(target.window, kAXTitleAttribute) ?? ""
        guard (frontID == "com.apple.TextEdit" && title.contains("insertion-check.txt")) ||
              (frontID == "com.google.Chrome" && title.contains("SpeakOrally input probe 7498e0a6")) else {
            print("FAIL active window is not the dedicated synthetic fixture; no insertion attempted")
            return false
        }
        switch await target.insert("语音回填测试完成。", applicationChanged: false) {
        case .inserted(let note):
            InsertionDiagnostics.finish("inserted")
            print("PASS verified cross-process insertion in \(frontID); \(note ?? "clipboard restored")")
            return true
        case .retained(let reason), .uncertain(let reason):
            InsertionDiagnostics.finish("probe-failed")
            print("FAIL \(reason)")
            print(InsertionDiagnostics.report())
            return false
        }
    }
    #endif
}

enum CaptureFailure: Error {
    case permission, secure, focus, unsupported
    var message: String {
        switch self {
        case .permission: return "未授权辅助功能，文字将保留供复制。"
        case .secure: return "安全输入框不会自动填入，文字将保留供复制。"
        case .focus: return "请先把光标放在其他应用的输入框中。"
        case .unsupported: return "无法确认或安全写入这个输入框，文字将保留供复制。"
        }
    }
}
