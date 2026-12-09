import SwiftUI

struct SettingsView: View {
    let store: PartnerStore
    @State private var searchProvider = WebSearchTool.Provider.brave
    @State private var searchKey = ""
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
        form
            .formStyle(.grouped)
            .frame(width: 460, height: 860)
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
        @Bindable var replyNotifier = store.replyNotifier
        @Bindable var calendarTool = store.calendarTool
        @Bindable var locationTool = store.locationTool
        @Bindable var contactsTool = store.contactsTool
        @Bindable var fetchTool = store.fetchTool
        @Bindable var reminderTool = store.reminderTool
        @Bindable var placeSearchTool = store.placeSearchTool
        @Bindable var weatherTool = store.weatherTool
        @Bindable var healthTool = store.healthTool
        @Bindable var clipboardTool = store.clipboardTool
        @Bindable var geofenceTool = store.geofenceTool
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
                Toggle(isOn: $replyNotifier.isEnabled) {
                    Label("回复通知", systemImage: "bell.badge")
                }
                .accessibilityIdentifier("replyNotificationToggle")
            } header: {
                Text("后台运行")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("发起请求后离开 app，进行中的回复会在后台继续运行一小段时间。")
                    Text("回复到达时，如果你不在该对话中，Partner 会发送一条本地通知，内容为对话标题和回复摘要。首次开启会请求通知权限。")
                }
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
                    Text("你确认后，Partner 会将新日程添加到系统默认日历。修改或删除日程同样需要你的确认。")
                }
            }
            Section {
                Toggle(isOn: $reminderTool.isReadEnabled) {
                    Label("读取提醒事项", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("reminderReadToolToggle")
            } footer: {
                Text("列出提醒时，提醒的标题和时间会发送给当前模型提供商。你确认后，Partner 才会完成或删除提醒。")
            }
            Section {
                Toggle(isOn: $locationTool.isEnabled) {
                    Label("读取位置", systemImage: "location")
                }
                .accessibilityIdentifier("locationToolToggle")
            } footer: {
                Text("需要当前位置时，Partner 会读取一次定位，并将坐标、精度和尽力解析的地址发送给当前模型提供商。")
            }
            Section {
                Toggle(isOn: $placeSearchTool.isEnabled) {
                    Label("地点搜索", systemImage: "mappin.and.ellipse")
                }
                .accessibilityIdentifier("placeSearchToolToggle")
                Toggle(isOn: $weatherTool.isEnabled) {
                    Label("天气查询", systemImage: "cloud.sun")
                }
                .accessibilityIdentifier("weatherToolToggle")
            } header: {
                Text("地点和天气")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("搜索地点或查询天气时，查询内容、位置和相关结果会发送给当前模型提供商。地点搜索和天气查询未提供坐标时会读取一次当前位置。")
                    Text("天气数据来自 Apple WeatherKit。")
                }
            }
            Section {
                Toggle(isOn: $healthTool.isEnabled) {
                    Label("读取健康数据", systemImage: "heart.text.square")
                }
                .accessibilityIdentifier("healthToolToggle")
            } footer: {
                Text("首次读取时系统会请求健康权限。步数、睡眠和锻炼的汇总结果会发送给当前模型提供商。")
            }
            Section {
                Toggle(isOn: $geofenceTool.isEnabled) {
                    Label("地理围栏提醒", systemImage: "mappin.circle")
                }
                .accessibilityIdentifier("geofenceToolToggle")
            } footer: {
                Text("开启时需要「始终」位置权限，仅用于在你设置到达或离开地点时发出本地通知。围栏数据只保存在本机。关闭开关会停止全部围栏监测。")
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
                Toggle(isOn: $clipboardTool.isReadEnabled) {
                    Label("读取剪贴板", systemImage: "doc.on.clipboard")
                }
                .accessibilityIdentifier("clipboardReadToolToggle")
                Toggle(isOn: $clipboardTool.isWriteEnabled) {
                    Label("写入剪贴板", systemImage: "tray.and.arrow.down")
                }
                .accessibilityIdentifier("clipboardWriteToolToggle")
            } footer: {
                Text("读取时，剪贴板文本（可能包含敏感信息）会发送给当前模型提供商。你确认后，Partner 才会用新文本覆盖剪贴板。")
            }
            Section {
                Picker("搜索引擎", selection: $searchProvider) {
                    ForEach(WebSearchTool.Provider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
                SecureField("API Key", text: $searchKey)
                    .accessibilityIdentifier("webSearchKeyField")
                Button("保存搜索设置") { store.setSearchSettings(searchProvider, key: searchKey) }
                    .accessibilityIdentifier("webSearchSaveButton")
            } header: {
                Text("网页搜索")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("配置后模型可以调用 search_web 搜索网页。搜索词和结果摘要会发给所选搜索引擎和当前模型提供商。")
                    Text("Key 保存在本机钥匙串。Brave 和 Tavily 都提供免费额度。")
                }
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
        .onAppear {
            searchProvider = store.webSearchTool.settings.provider
            searchKey = store.webSearchTool.settings.key
        }
    }
}
