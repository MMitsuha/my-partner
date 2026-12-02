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

struct MessageView: View {
    let message: Message
    let chatID: UUID
    let store: PartnerStore
    let isStreaming: Bool
    @State private var attachmentToRemove: ChatAttachment?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if message.role == "assistant" { Signature(size: 18) }
            else { Text("你").font(.caption).foregroundStyle(.secondary) }
            if let attachments = message.attachments, !attachments.isEmpty {
                AttachmentStrip(attachments: attachments, files: store.attachmentFiles) { item in
                    attachmentToRemove = item
                }
                .disabled(store.runningID == chatID)
                .confirmationDialog("从这条消息中移除附件？", isPresented: Binding(
                    get: { attachmentToRemove != nil }, set: { if !$0 { attachmentToRemove = nil } }
                ), titleVisibility: .visible, presenting: attachmentToRemove) { item in
                    Button("移除", role: .destructive) {
                        store.removeAttachment(item, from: chatID, messageID: message.id)
                    }
                } message: { item in Text(verbatim: item.name) }
            }
            if message.role == "assistant" {
                AssistantReply(message: message, isStreaming: isStreaming)
            } else if !message.text.isEmpty {
                ReplyMarkdown(source: message.text, role: message.role).equatable()
            }
            ForEach(message.actions) { action in
                VStack(alignment: .leading, spacing: 8) {
                    Label(action.kind.cardTitle, systemImage: action.kind.cardIcon)
                        .font(.caption).foregroundStyle(.secondary)
                    Text(action.title).font(.headline)
                    if let date = action.date {
                        if let end = action.endDate {
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent("开始时间") { Text(date, format: Self.actionDateFormat) }
                                LabeledContent("结束时间") { Text(end, format: Self.actionDateFormat) }
                            }
                            .font(.subheadline)
                        } else {
                            Text(date, format: Self.actionDateFormat).font(.subheadline)
                        }
                    }
                    if let contact = action.contact {
                        VStack(alignment: .leading, spacing: 4) {
                            if action.kind == .updateContact {
                                if let givenName = contact.givenName {
                                    LabeledContent("修改名字") { Text(verbatim: givenName) }
                                }
                                if let familyName = contact.familyName {
                                    LabeledContent("修改姓氏") { Text(verbatim: familyName) }
                                }
                            }
                            if let phone = contact.phone {
                                LabeledContent("添加电话") { Text(verbatim: phone) }
                            }
                            if let email = contact.email {
                                LabeledContent("添加邮箱") { Text(verbatim: email) }
                            }
                        }
                        .font(.subheadline)
                    }
                    if action.decision == .pending {
                        HStack {
                            Button(action.kind.confirmTitle) {
                                Task { await store.decide(action, messageID: message.id, save: true) }
                            }.buttonStyle(.borderedProminent)
                            Button("跳过") { Task { await store.decide(action, messageID: message.id, save: false) } }
                                .buttonStyle(.bordered)
                        }.disabled(store.confirming.contains(action.id))
                    } else {
                        Text(action.decision == .saved ? "已保存" : "未保存").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let actionDateFormat = Date.FormatStyle.dateTime.year().month(.abbreviated).day().hour().minute()
}

private extension Proposal {
    var cardTitle: LocalizedStringKey {
        switch self {
        case .memory: "记住的事"
        case .reminder: "提醒事项"
        case .calendarEvent: "日历日程"
        case .newContact: "新建联系人"
        case .updateContact: "修改联系人"
        }
    }

    var cardIcon: String {
        switch self {
        case .memory: "bookmark"
        case .reminder: "bell"
        case .calendarEvent: "calendar"
        case .newContact, .updateContact: "person.crop.rectangle"
        }
    }

    var confirmTitle: LocalizedStringKey {
        switch self {
        case .memory: "记住"
        case .reminder: "添加到提醒事项"
        case .calendarEvent: "添加到日历"
        case .newContact: "添加到通讯录"
        case .updateContact: "保存联系人"
        }
    }
}
