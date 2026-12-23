import AppKit
import SwiftUI

private final class NonActivatingDictationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationPanelController {
    private var panel: NonActivatingDictationPanel?

    func show(state: AppState) {
        if panel == nil {
            let window = NonActivatingDictationPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 48),
                                                    styleMask: [.borderless, .nonactivatingPanel],
                                                    backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.isFloatingPanel = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.level = .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            window.contentView = NSHostingView(rootView: DictationPanelView(state: state))
            panel = window
        }
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let bounds = screen?.visibleFrame {
            let width = min(CGFloat(300), bounds.width - 20)
            panel.setFrame(NSRect(x: bounds.midX - width / 2, y: bounds.minY + 24, width: width, height: 48), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
}

private struct DictationPanelView: View {
    @ObservedObject var state: AppState

    var body: some View {
        DictationPanelContent(phase: state.phase, feedback: state.systemFeedback, elapsed: state.elapsed,
                              audioLevel: state.audioLevel,
                              processingTitle: state.processingTitle,
                              issueTitle: state.panelIssueTitle,
                              insertionInFlight: state.insertionInFlight,
                              cancel: { state.cancel() }, finish: { state.finishRecording() },
                              send: { state.sendPendingAudio() }, open: { state.openMainWindow() },
                              hide: { state.hideSystemPanel() })
    }
}

struct VoiceLevelMeter: View {
    let level: Float
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "waveform").font(.system(size: 14, weight: .semibold))
            } else {
                HStack(alignment: .center, spacing: 1.7) {
                    ForEach(Array([0.42, 0.74, 1.0, 0.72, 0.42].enumerated()), id: \.offset) { _, weight in
                        Capsule().frame(width: 2.4, height: 3 + CGFloat(max(0, min(1, level))) * 15 * CGFloat(weight))
                    }
                }
                .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .foregroundStyle(color)
        .frame(width: 20, height: 22)
        .accessibilityHidden(true)
    }
}

/// A compact, non-activating status pill with an actual input-level meter.
struct DictationPanelContent: View {
    let phase: AppState.Phase
    let feedback: AppState.SystemFeedback
    let elapsed: TimeInterval
    var audioLevel: Float = 0
    var processingTitle = "正在整理"
    var issueTitle = "需要处理"
    let insertionInFlight: Bool
    var cancel: () -> Void = {}
    var finish: () -> Void = {}
    var send: () -> Void = {}
    var open: () -> Void = {}
    var hide: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            if phase == .recording {
                VoiceLevelMeter(level: audioLevel, color: indicatorColor)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(indicatorColor)
                    .frame(width: 20)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.96))
                .lineLimit(1)
            if phase == .recording {
                Text(duration)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(Color(red: 0.11, green: 0.115, blue: 0.13)))
        .overlay(Capsule().stroke(Color.white.opacity(0.13), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        if phase == .recording { return "waveform" }
        if phase == .failed || feedback == .retained || feedback == .uncertain || feedback == .clipboardNotice {
            return "exclamationmark.circle"
        }
        if feedback == .inserted { return "checkmark.circle" }
        return "ellipsis.circle"
    }

    private var indicatorColor: Color {
        if phase == .recording { return Color(red: 0.98, green: 0.39, blue: 0.35) }
        if phase == .failed || feedback == .retained || feedback == .uncertain || feedback == .clipboardNotice {
            return Color(red: 0.96, green: 0.72, blue: 0.38)
        }
        return Color.white.opacity(0.72)
    }

    private var title: String {
        switch phase {
        case .requestingPermission: return "准备录音"
        case .recording: return "正在聆听"
        case .processing: return processingTitle
        case .readyToSend: return "录音已到上限"
        case .failed: return issueTitle
        case .idle:
            switch feedback {
            case .inserted: return "已填入"
            case .clipboardNotice: return "已填入，检查剪贴板"
            case .retained: return issueTitle
            case .uncertain: return "请检查输入框"
            case .none: return "随言"
            }
        }
    }

    private var duration: String {
        let seconds = Int(elapsed)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.09)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .recording:
            iconButton("xmark", label: "取消录音", action: cancel)
            iconButton("stop.fill", label: "结束录音", action: finish)
        case .requestingPermission, .processing:
            if !insertionInFlight { iconButton("xmark", label: "取消处理", action: cancel) }
        case .readyToSend:
            Button("丢弃", action: cancel).buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.65))
            Button("处理", action: send).buttonStyle(.plain).foregroundStyle(Color.white)
        case .failed:
            Button("查看", action: open).buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.8))
            iconButton("xmark", label: "关闭提示", action: hide)
        case .idle:
            if feedback == .retained || feedback == .uncertain || feedback == .clipboardNotice {
                Button("查看", action: open).buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.8))
                    .accessibilityLabel("查看听写结果")
            }
        }
    }
}

#if SPEAKORALLY_DEVELOPMENT
@MainActor
enum DictationPanelPreview {
    static func write(to path: String) throws {
        let gallery = VStack(spacing: 16) {
            DictationPanelContent(phase: .recording, feedback: .none, elapsed: 11, audioLevel: 0, insertionInFlight: false)
            DictationPanelContent(phase: .recording, feedback: .none, elapsed: 12, audioLevel: 0.72, insertionInFlight: false)
            DictationPanelContent(phase: .processing, feedback: .none, elapsed: 0, insertionInFlight: false)
            DictationPanelContent(phase: .idle, feedback: .uncertain, elapsed: 0, insertionInFlight: false)
        }
        .frame(width: 300, height: 240)
        .padding(24)
        .background(Color(red: 0.88, green: 0.89, blue: 0.91))
        let renderer = ImageRenderer(content: gallery)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff), let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
#endif
