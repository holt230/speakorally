import SwiftUI

struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("关于").font(.system(size: 26, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 18) {
                    if let icon = AppArtwork.icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                            .frame(width: 72, height: 72).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("随言").font(.system(size: 24, weight: .semibold))
                        Text("说出来，写下来。")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    Text("版本").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(AppMetadata.version) (\(AppMetadata.build))").textSelection(.enabled)
                }.font(.system(size: 13))
                Text("将口述整理成自然文字，在你需要的位置输入。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.16)))
        }
    }
}
