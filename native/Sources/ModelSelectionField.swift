import SwiftUI

struct ModelSelectionField: View {
    let placeholder: String
    @Binding var selection: String
    let models: [String]
    let isLoading: Bool
    let message: String
    let fetch: () -> Void
    @State private var showingModels = false
    @State private var search = ""

    private var filtered: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(placeholder, text: $selection).textFieldStyle(.roundedBorder)
                Button(isLoading ? "获取中…" : "获取模型", action: fetch)
                    .disabled(isLoading)
                    .help("使用当前填写的地址与密钥查询；留空时使用该服务的已有配置。")
                if !models.isEmpty {
                    Button { search = ""; showingModels = true } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel("从获取的模型列表选择")
                    .popover(isPresented: $showingModels, arrowEdge: .bottom) { modelPicker }
                }
            }
            if !message.isEmpty {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择模型").font(.system(size: 14, weight: .semibold))
            TextField("搜索模型", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(filtered.prefix(200)), id: \.self) { model in
                        Button { selection = model; showingModels = false } label: {
                            HStack {
                                Text(model).font(.system(size: 12)).lineLimit(2)
                                Spacer(minLength: 8)
                                if model == selection { Image(systemName: "checkmark").font(.system(size: 11)) }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 240)
            if filtered.isEmpty { Text("没有匹配的模型").font(.system(size: 11)).foregroundStyle(.secondary) }
            if filtered.count > 200 {
                Text("显示前 200 个，请输入名称缩小范围。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width: 330)
    }
}
