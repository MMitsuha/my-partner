import SwiftUI

struct SettingsView: View {
    let store: PartnerStore
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
        form
            .formStyle(.grouped)
            .frame(width: 460, height: 680)
        #else
        NavigationStack {
            form
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        #endif
    }

    private var form: some View {
        @Bindable var calendarTool = store.calendarTool
        @Bindable var locationTool = store.locationTool
        @Bindable var contactsTool = store.contactsTool
        @Bindable var fetchTool = store.fetchTool
        return Form {
            Section {
                Toggle(isOn: Binding(get: { store.syncEnabled }, set: store.setSyncEnabled)) {
                    Label("iCloud 同步对话", systemImage: "icloud")
                }
                .accessibilityIdentifier("conversationSyncToggle")
                if store.syncEnabled {
                    if store.isSyncing { ProgressView("正在同步对话…") }
                    else {
                        if let status = store.syncStatus { Text(status).font(.footnote).foregroundStyle(.secondary) }
                        Button("立即同步") { store.syncNow() }
                    }
                }
            } footer: {
                Text("开启后，已有对话和已发送的附件会同步到当前 iCloud 账户。草稿和记忆仅保存在本机。")
            }
            Section {
                Toggle(isOn: $calendarTool.isEnabled) {
                    Label("读取日历日程", systemImage: "calendar")
                }
                .accessibilityIdentifier("calendarToolToggle")
                Toggle(isOn: $calendarTool.isWriteEnabled) {
                    Label("写入日历", systemImage: "calendar.badge.plus")
                }
                .accessibilityIdentifier("calendarWriteToolToggle")
            } header: {
                Text("Agent 工具")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("首次查询时，系统会请求日历权限。查询到的日程标题和时间会发送给当前对话使用的模型提供商。")
                    Text("你确认后，Partner 会将新日程添加到系统默认日历。")
                }
            }
            Section {
                Toggle(isOn: $locationTool.isEnabled) {
                    Label("读取位置", systemImage: "location")
                }
                .accessibilityIdentifier("locationToolToggle")
            } footer: {
                Text("需要当前位置时，Partner 会读取一次定位，并将坐标和精度发送给当前模型提供商。")
            }
            Section {
                Toggle(isOn: $fetchTool.isEnabled) {
                    Label("联网获取网页", systemImage: "globe")
                }
                .accessibilityIdentifier("fetchToolToggle")
            } footer: {
                Text("需要网页内容时，Partner 会向该地址发起网络请求，并将读取的内容发送给当前模型提供商。仅支持公开的 http 或 https 地址，无法访问本机或局域网地址。")
            }
            Section {
                Toggle(isOn: $contactsTool.isReadEnabled) {
                    Label("读取通讯录", systemImage: "person.crop.rectangle")
                }
                .accessibilityIdentifier("contactsReadToolToggle")
                Toggle(isOn: $contactsTool.isWriteEnabled) {
                    Label("写入通讯录", systemImage: "person.crop.circle.badge.plus")
                }
                .accessibilityIdentifier("contactsWriteToolToggle")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("查找或列出联系人时，Partner 会将结果中的姓名、电话和邮箱发送给当前模型提供商。列出全部联系人会发送所有获准访问的记录。")
                    Text("你确认后，Partner 才会新建或修改联系人。修改前需要先查找联系人。")
                }
            }
            Section {
                TextField("给 Partner 的额外指令，例如希望它采用的语气或回复格式。",
                          text: Binding(get: { store.library.customPrompt ?? "" }, set: store.setCustomPrompt),
                          axis: .vertical)
                    .lineLimit(3...8)
                    .accessibilityIdentifier("customPromptField")
            } header: {
                Text("自定义提示词")
            } footer: {
                Text("自定义提示词会附加到每轮对话的系统指令中，仅保存在本机，不会同步到 iCloud。")
            }
        }
    }
}
