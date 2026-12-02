import SwiftUI

struct RootView: View {
    @Bindable var store: PartnerStore
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if let error = store.libraryLoadError {
                ContentUnavailableView {
                    Label("无法打开本机资料库", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("重新读取") { store.retryLibraryLoad() }
                    if error is DecodingError {
                        Button("保留原文件并新建资料库") { store.archiveUnreadableLibrary() }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    #if os(macOS)
                    TopicList(store: store).frame(width: 211).background(Paper(dark: scheme == .dark).rail)
                    Divider()
                    #endif
                    ConversationView(store: store)
                }
            }
        }
        .background(Paper(dark: scheme == .dark).page)
        .tint(Paper(dark: scheme == .dark).rust)
        .sheet(item: $store.panel) { panel in
            Group {
                switch panel {
                case .topics: TopicList(store: store)
                case .memory: MemoryPanel(store: store)
                case .connection: ProviderPanel(store: store)
                #if os(iOS)
                case .settings:
                    SettingsView(calendarTool: store.calendarTool, locationTool: store.locationTool, contactsTool: store.contactsTool)
                #endif
                }
            }
            #if os(macOS)
            .frame(minWidth: 430, minHeight: 380)
            #else
            .presentationDragIndicator(.visible)
            #endif
        }
        .alert("Partner", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("好") { store.notice = nil }
        } message: { Text(store.notice ?? "") }
    }
}

struct TopicList: View {
    let store: PartnerStore
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Signature(size: 25)
            Button { store.newChat() } label: { Label("开启新话题", systemImage: "square.and.pencil") }
            Text("最近聊过").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.library.conversations.filter { !$0.isBlank }) { chat in
                        Button { store.select(chat.id) } label: {
                            Text(chat.messages.isEmpty ? String(localized: "新的话题") : chat.title).lineLimit(2).multilineTextAlignment(.leading)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(chat.id == store.current.id ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            Button { store.panel = .memory } label: { Label("记住的事", systemImage: "bookmark") }
            Button { store.panel = .connection } label: { Label("模型提供商", systemImage: "slider.horizontal.3") }
            #if os(macOS)
            SettingsLink { Label("设置", systemImage: "gearshape") }
            #else
            Button { store.panel = .settings } label: { Label("设置", systemImage: "gearshape") }
            #endif
        }
        .labelStyle(TopicActionLabelStyle())
        .buttonStyle(.plain).padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct TopicActionLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: iconWidth)
            configuration.title
        }
    }
}
