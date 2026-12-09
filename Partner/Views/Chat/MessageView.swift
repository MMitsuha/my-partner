import SwiftUI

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
                                if let detail = action.targetContactDetail {
                                    LabeledContent("现有联系方式") { Text(verbatim: detail) }
                                }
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
                    if let mail = action.mail {
                        VStack(alignment: .leading, spacing: 4) {
                            if let to = mail.to { LabeledContent("收件人") { Text(verbatim: to) } }
                            if let body = mail.body { LabeledContent("正文预览") { Text(verbatim: body) } }
                        }
                        .font(.subheadline)
                    }
                    if let fence = action.geofence {
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent("地点") { Text(verbatim: fence.name) }
                            if let address = fence.address { LabeledContent("地址") { Text(verbatim: address) } }
                            LabeledContent("触发") {
                                Text(fence.event == .enter ? String(localized: "到达时") : String(localized: "离开时"))
                            }
                        }
                        .font(.subheadline)
                    }
                    decisionControls(for: action)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func decisionControls(for action: ActionDraft) -> some View {
        if store.library.importedActions?.contains(action.id) == true,
           action.decision == .pending || action.decision == .contactCreationUnverified {
            Text("请在创建此卡片的设备上确认。").font(.caption).foregroundStyle(.secondary)
        } else {
            localDecisionControls(for: action)
        }
    }

    @ViewBuilder
    private func localDecisionControls(for action: ActionDraft) -> some View {
        switch action.decision {
        case .pending:
            HStack {
                Button(action.kind.confirmTitle) {
                    Task { await store.decide(action, messageID: message.id, save: true) }
                }.buttonStyle(.borderedProminent)
                Button("跳过") { Task { await store.decide(action, messageID: message.id, save: false) } }
                    .buttonStyle(.bordered)
            }.disabled(store.confirming.contains(action.id))
        case .contactCreationUnverified:
            if store.confirming.contains(action.id) {
                ProgressView("正在添加联系人…").controlSize(.small)
            } else {
                Text("请打开通讯录，核对这位联系人是否已创建。")
                    .font(.subheadline)
                HStack {
                    Button("已创建") {
                        store.resolveContactCreation(action, messageID: message.id, wasCreated: true)
                    }
                    Button("未创建") {
                        store.resolveContactCreation(action, messageID: message.id, wasCreated: false)
                    }
                }.buttonStyle(.bordered)
            }
        case .saved, .dismissed:
            Text(action.decision == .saved ? "已保存" : "未保存").font(.caption).foregroundStyle(.secondary)
        }
    }

    private static let actionDateFormat = Date.FormatStyle.dateTime.year().month(.abbreviated).day().hour().minute()
}

private extension Proposal {
    var cardTitle: LocalizedStringKey {
        switch self {
        case .memory: "记住的事"
        case .reminder: "提醒事项"
        case .localNotification: "本地通知"
        case .calendarEvent: "日历日程"
        case .calendarUpdate: "修改日程"
        case .calendarDelete: "删除日程"
        case .newContact: "新建联系人"
        case .updateContact: "修改联系人"
        case .mailDraft: "邮件草稿"
        case .clipboardWrite: "剪贴板"
        case .reminderDone: "完成提醒"
        case .reminderDelete: "删除提醒"
        case .geofence: "地理围栏提醒"
        }
    }

    var cardIcon: String {
        switch self {
        case .memory: "bookmark"
        case .reminder, .reminderDone: "bell"
        case .reminderDelete: "bell.slash"
        case .localNotification: "bell.badge"
        case .calendarEvent, .calendarUpdate: "calendar"
        case .calendarDelete: "calendar.badge.minus"
        case .newContact, .updateContact: "person.crop.rectangle"
        case .mailDraft: "envelope"
        case .clipboardWrite: "doc.on.clipboard"
        case .geofence: "mappin.circle"
        }
    }

    var confirmTitle: LocalizedStringKey {
        switch self {
        case .memory: "记住"
        case .reminder: "添加到提醒事项"
        case .localNotification: "安排通知"
        case .calendarEvent: "添加到日历"
        case .calendarUpdate: "保存修改"
        case .calendarDelete: "删除日程"
        case .newContact: "添加到通讯录"
        case .updateContact: "保存联系人"
        case .mailDraft: "打开邮件"
        case .clipboardWrite: "复制到剪贴板"
        case .reminderDone: "标记完成"
        case .reminderDelete: "删除提醒"
        case .geofence: "开始监测"
        }
    }
}
