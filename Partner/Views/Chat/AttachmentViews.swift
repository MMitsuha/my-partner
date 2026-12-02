import SwiftUI
import PhotosUI

struct AttachmentMenu: View {
    let store: PartnerStore
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var photo: PhotosPickerItem?
    @State private var destination: UUID?

    var body: some View {
        let importing = store.importingAttachments.contains(store.current.id)
        Menu {
            Button {
                destination = store.current.id
                choosingPhoto = true
            } label: { Label("照片图库", systemImage: "photo.on.rectangle") }
            Button {
                destination = store.current.id
                choosingFile = true
            } label: { Label("选择文件", systemImage: "folder") }
        } label: {
            ZStack {
                if importing { ProgressView().controlSize(.small) }
                else { Image(systemName: "plus.circle").font(.title2).foregroundStyle(.secondary) }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(importing ? "正在添加附件" : "添加附件")
        .disabled(importing)
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item, let destination else { return }
            photo = nil
            store.importAttachment(to: destination) { files in
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw PartnerError("无法加载所选照片。")
                }
                return try await files.importPhoto(data)
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: AttachmentFiles.allowedTypes) { result in
            guard let destination else { return }
            switch result {
            case .success(let url):
                store.importAttachment(to: destination) { try await $0.importFile(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { store.notice = error.localizedDescription }
            }
        }
    }
}

struct AttachmentStrip: View {
    let attachments: [ChatAttachment]
    let files: AttachmentFiles
    var remove: ((ChatAttachment) -> Void)?

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(attachments) { item in
                        HStack(spacing: 6) {
                            AttachmentIcon(attachment: item, files: files)
                            Text(item.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: 150)
                            if let remove {
                                Button { remove(item) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                        .frame(minWidth: 32, minHeight: 36)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除\(item.name)")
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

private struct AttachmentIcon: View {
    let attachment: ChatAttachment
    let files: AttachmentFiles
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: attachment.isImage ? "photo" : "doc.text").foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: attachment.id) { thumbnail = await files.thumbnail(for: attachment) }
    }
}
