import SwiftUI

struct WorkflowProgressView: View {
    @ObservedObject var state: AppState
    private let titles = ["语音识别", "文字整理", "填回输入框"]

    var body: some View {
        HStack(spacing: 9) {
            ForEach(0..<3) { index in
                HStack(spacing: 6) {
                    Image(systemName: completed(index) ? "checkmark.circle.fill" : active(index) ? "circle.inset.filled" : "circle")
                        .font(.system(size: 12))
                    Text(index == 2 && !state.autoInsertEnabled ? "保留文字" : titles[index])
                        .font(.system(size: 11, weight: active(index) ? .medium : .regular))
                }
                .foregroundStyle(active(index) ? Color.accentColor : completed(index) ? Color.primary.opacity(0.75) : Color.secondary)
                if index < 2 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func active(_ index: Int) -> Bool {
        switch state.processingStep {
        case .recognizing: return state.phase == .processing && index == 0
        case .polishing: return state.phase == .processing && index == 1
        case .inserting: return state.phase == .processing && index == 2
        case .none: return state.phase == .recording && index == 0
        }
    }

    private func completed(_ index: Int) -> Bool {
        switch index {
        case 0: return !state.transcript.isEmpty
        case 1: return state.resultPolished
        default: return state.systemFeedback == .inserted || state.systemFeedback == .clipboardNotice
        }
    }
}
