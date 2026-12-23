import AppKit
import Carbon
import SwiftUI

/// Captures only key events delivered to our own frontmost settings window.
struct ShortcutRecorder: View {
    @EnvironmentObject private var state: AppState
    @State private var monitor: Any?
    @State private var listening = false
    @State private var pending: DictationShortcut?
    @State private var pendingSingle: DictationShortcut?
    @State private var hint = ""

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button(listening ? "按下快捷键…" : state.shortcut.label) {
                if listening { finish(nil) } else { begin() }
            }
            .frame(minWidth: 120)
            .accessibilityLabel(listening ? "取消录制快捷键" : "录制自定义快捷键，当前为 \(state.shortcut.label)")
            .help(listening ? "按 Esc 取消" : "点击后按下新的快捷键")
            if !hint.isEmpty {
                Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { finish(nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if listening { finish(nil) }
        }
    }

    private func begin() {
        guard state.beginShortcutCapture() else { return }
        listening = true
        hint = ""
        pending = nil
        pendingSingle = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { event in
            guard listening else { return event }
            if event.type == .flagsChanged {
                if let single = pendingSingle, let flag = SingleModifierTracker.flag(for: UInt16(single.keyCode)) {
                    if UInt32(event.keyCode) == single.keyCode, !event.modifierFlags.contains(flag) {
                        finish(single)
                    } else if UInt32(event.keyCode) != single.keyCode {
                        pendingSingle = nil
                    }
                } else if pending == nil, let single = DictationShortcut.singleModifier(event.keyCode),
                          let flag = SingleModifierTracker.flag(for: event.keyCode) {
                    let relevant = event.modifierFlags.intersection([.control, .option, .shift, .command, .function])
                    if relevant == flag {
                        pendingSingle = single
                        hint = "松开单键以保存。"
                    }
                }
                return event
            }
            if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape) {
                finish(nil)
                return nil
            }
            if let candidate = pending {
                if event.type == .keyUp, UInt32(event.keyCode) == candidate.keyCode { finish(candidate) }
                return nil
            }
            guard event.type == .keyDown, !event.isARepeat else { return nil }
            pendingSingle = nil
            switch DictationShortcut.capture(event) {
            case .success(let candidate):
                hint = "松开按键以保存。"
                pending = candidate
            case .failure(let error):
                hint = error.message
            }
            return nil
        }
        if monitor == nil {
            finish(nil)
            hint = "无法启动快捷键录制。"
        }
    }

    private func finish(_ candidate: DictationShortcut?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard listening else { return }
        listening = false
        pending = nil
        pendingSingle = nil
        hint = ""
        state.finishShortcutCapture(candidate)
    }
}
