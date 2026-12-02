import SwiftUI

struct ConversationView: View {
    let store: PartnerStore
    @FocusState private var writing: Bool
    @Environment(\.colorScheme) private var scheme
    private var paper: Paper { Paper(dark: scheme == .dark) }
    private var chat: Conversation { store.current }
    private var pending: Message? { store.runningID == chat.id ? store.partial : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                #if os(iOS)
                Button { writing = false; store.panel = .topics } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("话题和设置").frame(width: 44, height: 44)
                #endif
                Text(chat.messages.isEmpty ? "Partner" : chat.title)
                    .lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ProviderSwitcher(store: store).font(.subheadline).foregroundStyle(.secondary)
                Button { writing = false; store.newChat() } label: { Image(systemName: "square.and.pencil") }
                    .frame(width: 44, height: 44).accessibilityLabel("开启新话题")
            }
            .buttonStyle(.plain).padding(.horizontal, 12)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if chat.messages.isEmpty {
                            welcome
                        }
                        ForEach(chat.messages + (pending.map { [$0] } ?? [])) { message in
                            MessageView(message: message, chatID: chat.id, store: store, isStreaming: message.id == pending?.id)
                        }
                        if pending == nil && chat.messages.last?.role == "user" {
                            Button("重新请求回复") { store.send(retry: true) }.buttonStyle(.bordered)
                        }
                        if !store.exampleChoices.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(store.exampleChoices, id: \.self) { choice in
                                    Button(choice.label) { store.chooseExample(choice) }
                                        .buttonStyle(.bordered).clipShape(Capsule())
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 630, alignment: .leading).padding(24)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: chat.id) { _, _ in scroll.scrollTo("end") }
                .onChange(of: chat.messages.count) { _, _ in scroll.scrollTo("end") }
                .onChange(of: pending?.text) { _, _ in scroll.scrollTo("end") }
                .onChange(of: pending?.reasoning?.isEmpty == false) { _, _ in scroll.scrollTo("end") }
            }
            composer
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Signature(size: 26)
            Text("今天想聊点什么？")
                .font(.system(.largeTitle, design: .serif, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Opening.allCases, id: \.self) { opening in
                    Button {
                        store.setDraft(opening.prompt)
                        writing = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: opening.symbol).foregroundStyle(paper.rust).frame(width: 22)
                            Text(opening.label)
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.secondary)
                        }.contentShape(Rectangle()).padding(.vertical, 11)
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
            Button { store.openExample() } label: { Label("试聊摄影示例", systemImage: "text.bubble") }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.subheadline)
        }.padding(.top, 22)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            AttachmentStrip(attachments: chat.draftAttachments ?? [], files: store.attachmentFiles) { attachment in
                store.removeAttachment(attachment, from: chat.id)
            }
            HStack(alignment: .bottom, spacing: 8) {
                AttachmentMenu(store: store)
                TextField("和 Partner 说说…", text: Binding(get: { chat.draft }, set: { store.setDraft($0) }), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...5).focused($writing).padding(.vertical, 6).frame(minHeight: 44)
                    .accessibilityLabel("消息")
                if store.runningID == chat.id {
                    Button { store.stop() } label: { Image(systemName: "stop.circle.fill").font(.title).frame(width: 44, height: 44) }
                        .accessibilityLabel("停止生成")
                } else {
                    Button { writing = false; store.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44) }
                        .disabled(!chat.canSendDraft || store.runningID != nil || store.importingAttachments.contains(chat.id))
                        .keyboardShortcut(.return, modifiers: [.command]).accessibilityLabel("发送")
                }
            }
        }
        .buttonStyle(.plain).padding(6)
        .background(paper.rail, in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).stroke(.primary.opacity(0.12)))
        .padding(.horizontal, 18).padding(.bottom, 12).frame(maxWidth: 690)
    }
}
