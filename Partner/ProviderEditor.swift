import SwiftUI

struct ProviderEditor: View {
    let store: PartnerStore
    let profileID: UUID
    let isNew: Bool
    @State private var name: String
    @State private var form: Connection
    @State private var error: String?
    @State private var testID: UUID?
    @State private var check = ConnectionCheck()
    @State private var testError: String?
    @State private var confirmRemoval = false
    @Environment(\.dismiss) private var dismiss

    init(store: PartnerStore, profile: ModelProvider, isNew: Bool) {
        self.store = store
        profileID = profile.id
        self.isNew = isNew
        _name = State(initialValue: profile.name)
        _form = State(initialValue: profile.connection)
    }

    var body: some View {
        Form {
            Section("提供商") {
                TextField("名称（可选）", text: $name)
                    .accessibilityIdentifier("providerName")
            }
            Section("连接设置") {
                Picker("API 协议", selection: Binding(get: { form.api }, set: { form.switchAPI(to: $0) })) {
                    ForEach(ProviderAPI.allCases, id: \.self) { api in Text(api.label).tag(api) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("providerAPI")
                TextField("Base URL", text: Binding(get: { form.base }, set: { value in
                    if let old = try? form.serviceURL(),
                       URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines))?.hasSameProviderOrigin(as: old) != true {
                        form.key = ""
                    }
                    form.base = value
                }))
                .accessibilityIdentifier("providerBaseURL")
                SecureField("API Key", text: $form.key)
                ProviderModelField(connection: $form)
            }
            Section {
                if testID != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(check.receivedText ? "正在测试工具调用…" : "正在测试文本回复…")
                        Spacer()
                        Button("停止") { resetTest() }
                    }
                } else {
                    Button("测试连接") {
                        resetTest()
                        testID = UUID()
                    }
                }
                if check.receivedText {
                    Label("文本回复正常", systemImage: "checkmark.circle")
                    Label(check.receivedStream ? "已收到流式输出" : "仅收到完整回复",
                          systemImage: check.receivedStream ? "checkmark.circle" : "info.circle")
                }
                if check.toolsCompleted {
                    Label("工具调用和结果回传正常", systemImage: "checkmark.circle")
                }
                if let testError {
                    Text(testError).foregroundStyle(.red).textSelection(.enabled)
                }
            } footer: {
                Text("使用固定测试消息，最多发起 3 次模型请求。")
            }
            Section {
                Text("密钥保存在本机钥匙串。发送时，当前话题和你保存的偏好会发给这里填写的服务。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !isNew {
                Section { Button("删除提供商", role: .destructive) { confirmRemoval = true } }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()
        .onChange(of: form) { _, _ in resetTest(); error = nil }
        .task(id: testID) {
            guard let id = testID else { return }
            do {
                try await ResponsesAgent().testConnection(form) { progress in
                    if testID == id && !Task.isCancelled { check = progress }
                }
            } catch {
                guard testID == id, !Task.isCancelled else { return }
                testError = check.receivedText
                    ? String(localized: "工具测试失败：\(error.localizedDescription)")
                    : String(localized: "连接测试失败：\(error.localizedDescription)")
            }
            if testID == id { testID = nil }
        }
        .navigationTitle(isNew ? "添加提供商" : "编辑提供商")
        .confirmationDialog("删除这个提供商及其密钥？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                do {
                    try store.updateProviders { $0.remove(profileID) }
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        let profile = ModelProvider(id: profileID, name: name, connection: form)
                        try store.updateProviders { try $0.save(profile) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func resetTest() {
        testID = nil
        check = ConnectionCheck()
        testError = nil
    }
}
