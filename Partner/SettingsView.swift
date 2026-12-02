import SwiftUI

struct SettingsView: View {
    @Bindable var calendarTool: CalendarTool
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
        form
            .formStyle(.grouped)
            .frame(width: 460, height: 240)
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
        Form {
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
        }
    }
}
