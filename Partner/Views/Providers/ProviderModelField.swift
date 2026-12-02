import SwiftUI

struct ProviderModelField: View {
    @Binding var connection: Connection
    @State private var models: [String] = []
    @State private var loading = false
    @State private var message: String?
    @State private var autoFilledBase: String?
    @State private var revision = 0

    private struct Lookup: Equatable {
        var base: String
        var key: String
        var api: ProviderAPI
        var revision: Int
    }

    private var lookup: Lookup {
        let trimmed = connection.trimmed
        return Lookup(base: trimmed.base, key: trimmed.key, api: trimmed.api, revision: revision)
    }

    var body: some View {
        let query = lookup
        HStack {
            TextField("模型 ID", text: Binding(get: { connection.model }, set: select))
            if loading {
                ProgressView().controlSize(.small).accessibilityLabel("正在获取模型")
            } else if models.isEmpty {
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).accessibilityLabel("刷新模型列表")
            } else {
                Menu {
                    ForEach(models, id: \.self) { id in
                        Button { select(id) } label: {
                            if id == connection.model { Label(id, systemImage: "checkmark") }
                            else { Text(verbatim: id) }
                        }
                    }
                    Divider()
                    Button("刷新模型列表") { revision += 1 }
                } label: { Label("选择模型", systemImage: "list.bullet") }
                .labelStyle(.iconOnly).accessibilityLabel("选择模型")
            }
        }
        .task(id: query) { await fetch(query) }
        if let message { Text(message).foregroundStyle(.secondary).font(.footnote) }
    }

    private func select(_ id: String) {
        autoFilledBase = nil
        connection.model = id
    }

    @MainActor private func fetch(_ query: Lookup) async {
        models = []
        message = nil
        loading = false
        if let autoFilledBase, autoFilledBase != query.base {
            connection.model = ""
            self.autoFilledBase = nil
        }
        let source = Connection(base: query.base, key: query.key, api: query.api)
        guard let url = try? source.serviceURL() else { return }
        if ["api.openai.com", "api.anthropic.com"].contains(url.host?.lowercased()), query.key.isEmpty {
            message = String(localized: "填写 API Key 后自动获取模型。")
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(650))
            guard query == lookup else { return }
            loading = true
            let ids = try await ResponsesAgent().listModels(using: source)
            guard !Task.isCancelled, query == lookup else { return }
            models = ids
            if let first = ids.first {
                if connection.trimmed.model.isEmpty || (autoFilledBase != nil && !ids.contains(connection.model)) {
                    connection.model = first
                    autoFilledBase = query.base
                }
            } else { message = String(localized: "服务返回了空列表，可以手动填写模型 ID。") }
        } catch {
            guard !Task.isCancelled, query == lookup else { return }
            message = String(localized: "模型列表获取失败：\(error.localizedDescription) 可以手动填写模型 ID。")
        }
        loading = false
    }
}
