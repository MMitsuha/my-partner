import SwiftUI

struct MemoryPanel: View {
    let store: PartnerStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if store.library.memories.isEmpty {
                    ContentUnavailableView("还没有保存的偏好", systemImage: "bookmark",
                                           description: Text("聊天时说「帮我记住」，就可以在这里查看。"))
                } else {
                    ForEach(store.library.memories) { memory in
                        HStack {
                            Text(memory.text)
                            Spacer()
                            Button("忘记", role: .destructive) { store.forget(memory.id) }
                        }
                    }
                }
            }
            .navigationTitle("记住的事")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
