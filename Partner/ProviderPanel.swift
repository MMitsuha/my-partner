import SwiftUI

struct ProviderPanel: View {
    let store: PartnerStore
    @State private var editingID: UUID?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            Group {
                if store.providers.profiles.isEmpty {
                    ContentUnavailableView {
                        Label("连接第一个提供商", systemImage: "point.3.connected.trianglepath.dotted")
                    } description: {
                        Text("连接 OpenAI Responses 或 Anthropic Messages 服务，用自己的 Key 开始聊天。")
                    } actions: {
                        Button("添加提供商") { editingID = UUID() }.buttonStyle(.borderedProminent)
                    }
                } else {
                    List(store.providers.profiles) { profile in
                        providerRow(profile).listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Paper(dark: scheme == .dark).page)
            .navigationTitle("模型提供商")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                if !store.providers.profiles.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button { editingID = UUID() } label: { Label("添加提供商", systemImage: "plus") }
                    }
                }
            }
            .navigationDestination(item: $editingID) { id in
                let existing = store.providers.profiles.first { $0.id == id }
                ProviderEditor(store: store, profile: existing ?? ModelProvider(id: id), isNew: existing == nil)
            }
            .alert("无法切换提供商", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func providerRow(_ profile: ModelProvider) -> some View {
        let selected = store.providers.active?.id == profile.id
        return HStack(spacing: 8) {
            Button {
                do { try store.selectProvider(profile.id) } catch { self.error = error.localizedDescription }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Paper(dark: scheme == .dark).rust : Color.secondary.opacity(0.55))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.displayName).font(.body.weight(.medium))
                        Text(profile.connection.model).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer()
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { editingID = profile.id } label: {
                Image(systemName: "pencil").foregroundStyle(.secondary).frame(width: 44, height: 44)
            }
            .accessibilityLabel("编辑 \(profile.displayName)")
        }
        .buttonStyle(.plain)
    }
}

struct ProviderSwitcher: View {
    let store: PartnerStore
    var body: some View {
        if let active = store.providers.active {
            Menu {
                Picker("提供商", selection: Binding(get: { active.id }, set: { id in
                    do { try store.selectProvider(id) } catch { store.notice = error.localizedDescription }
                })) {
                    ForEach(store.providers.profiles) { profile in
                        Text("\(profile.displayName) · \(profile.connection.model)").tag(profile.id)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button { store.panel = .connection } label: { Label("管理提供商", systemImage: "slider.horizontal.3") }
            } label: {
                HStack(spacing: 4) {
                    Text(active.displayName).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .frame(minHeight: 36)
            }
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("切换提供商，当前为 \(active.displayName)")
            .accessibilityIdentifier("providerSwitcher")
        } else {
            Button("连接模型") { store.panel = .connection }
        }
    }
}
