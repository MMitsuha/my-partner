import CloudKit

protocol ConversationSyncing {
    func account() async throws -> String
    func exchange(local: [UUID: CloudTopic], checkpoint: CloudCheckpoint, files: AttachmentFiles) async throws -> CloudCheckpoint
}

struct CloudConversationSync: ConversationSyncing {
    private let container: CKContainer
    private let zone = CKRecordZone(zoneName: "PartnerConversations")
    private var database: CKDatabase { container.privateCloudDatabase }

    init() throws {
        guard let name = Bundle.main.object(forInfoDictionaryKey: "PartnerCloudContainer") as? String,
              !name.isEmpty else {
            throw PartnerError("此版本需要使用支持 iCloud 的开发团队签名才能同步。")
        }
        container = CKContainer(identifier: name)
    }

    func account() async throws -> String {
        guard try await container.accountStatus() == .available else {
            throw PartnerError("请在系统设置中检查 iCloud 账户，再重试同步。")
        }
        return try await container.userRecordID().recordName
    }

    func exchange(local: [UUID: CloudTopic], checkpoint: CloudCheckpoint, files: AttachmentFiles) async throws -> CloudCheckpoint {
        var token = try checkpoint.token.flatMap {
            try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        if token == nil { _ = try await database.save(zone) }

        // Only fetch record IDs in the change feed. Attachment bytes are fetched
        // separately when missing locally and never downloaded just to check for changes.
        var changed = Set<UUID>()
        var restarted = false
        while true {
            try Task.checkCancellation()
            do {
                let page = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: token, desiredKeys: [])
                for (_, item) in page.modificationResultsByID {
                    let record = try item.get().record
                    if record.recordType == "PartnerTopic", let id = UUID(uuidString: record.recordID.recordName) {
                        changed.insert(id)
                    }
                }
                for item in page.deletions {
                    if let id = UUID(uuidString: item.recordID.recordName) {
                        changed.insert(id)
                    }
                }
                token = page.changeToken
                if !page.moreComing { break }
            } catch let error as CKError where !restarted && error.code == .changeTokenExpired {
                token = nil
                changed = []
                restarted = true
            }
        }

        var next = checkpoint
        // After losing the cursor, also reconcile records deleted since the last full fetch.
        if restarted { changed.formUnion(checkpoint.topics.keys) }
        changed.formUnion(local.keys.filter { local[$0] != checkpoint.topics[$0] })
        for id in changed.sorted(by: { $0.uuidString < $1.uuidString }) {
            try Task.checkCancellation()
            let recordID = CKRecord.ID(recordName: id.uuidString, zoneID: zone.zoneID)
            var record: CKRecord
            var remote: CloudTopic?
            do {
                record = try await database.record(for: recordID)
                guard let url = (record["history"] as? CKAsset)?.fileURL else { throw CocoaError(.fileReadCorruptFile) }
                remote = try JSONDecoder().decode(CloudTopic.self, from: Data(contentsOf: url))
                guard remote?.id == id else { throw CocoaError(.fileReadCorruptFile) }
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "PartnerTopic", recordID: recordID)
            }

            var serverVersion = remote
            if remote == nil, var tombstone = checkpoint.topics[id] {
                tombstone.messages = []
                serverVersion = tombstone
            }
            let topic: CloudTopic
            switch (local[id], serverVersion) {
            case let (ours?, theirs?): topic = CloudTopic.merge(base: checkpoint.topics[id], local: ours, remote: theirs)
            case let (ours?, nil): topic = ours
            case let (nil, theirs?): topic = theirs
            case (nil, nil): continue
            }
            try await downloadMissing(topic.attachments.intersection(remote?.attachments ?? []), topic: id, files: files)
            if topic != serverVersion {
                try Task.checkCancellation()
                try await save(topic, replacing: remote, record: record, files: files, account: checkpoint.account)
            }
            next.topics[id] = topic
        }
        if let token { next.token = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) }
        guard try await container.userRecordID().recordName == checkpoint.account else { throw CKError(.notAuthenticated) }
        return next
    }

    private func fileID(_ file: ChatAttachment, in topic: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(topic.uuidString)-\(file.id.uuidString)", zoneID: zone.zoneID)
    }

    private func downloadMissing(_ attachments: Set<ChatAttachment>, topic: UUID, files: AttachmentFiles) async throws {
        for item in attachments {
            let destination = files.url(for: item)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try Task.checkCancellation()
            let record = try await database.record(for: fileID(item, in: topic))
            guard let url = (record["file"] as? CKAsset)?.fileURL else { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
            try Data(contentsOf: url, options: .mappedIfSafe).write(to: destination, options: .atomic)
        }
    }

    private func save(_ topic: CloudTopic, replacing remote: CloudTopic?, record: CKRecord,
                      files: AttachmentFiles, account: String) async throws {
        let history = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: history) }
        try JSONEncoder().encode(topic).write(to: history)
        record["history"] = CKAsset(fileURL: history)
        let previous = remote?.attachments ?? []
        var records = [record]
        for item in topic.attachments.subtracting(previous) {
            let attachment = CKRecord(recordType: "PartnerAttachment", recordID: fileID(item, in: topic.id))
            let url = files.url(for: item)
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw PartnerError("无法读取已保存的附件「\(item.name)」。")
            }
            attachment["topic"] = CKRecord.Reference(recordID: record.recordID, action: .deleteSelf)
            attachment["file"] = CKAsset(fileURL: url)
            records.append(attachment)
        }
        let removals = previous.subtracting(topic.attachments).map { fileID($0, in: topic.id) }
        guard try await container.userRecordID().recordName == account else { throw CKError(.notAuthenticated) }
        try Task.checkCancellation()
        // The topic and its newly referenced assets become visible together. A
        // simultaneous writer changes the record tag and forces a fresh merge.
        let result = try await database.modifyRecords(saving: records, deleting: removals,
                                                      savePolicy: .ifServerRecordUnchanged, atomically: true)
        for saved in result.saveResults.values { _ = try saved.get() }
        for removed in result.deleteResults.values { try removed.get() }
    }
}
