import SwiftUI
import CloudKit

@main
struct PartnerApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = PartnerStore()

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                .task(id: scenePhase == .active && store.syncEnabled) {
                    guard scenePhase == .active, store.syncEnabled else { return }
                    while !Task.isCancelled {
                        store.syncNow()
                        do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    store.cloudAccountChanged()
                }
                #if os(macOS)
                .frame(minWidth: 720, minHeight: 520)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.flushDraft()
                }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.retryLibraryLoad() }
            else { store.flushDraft() }
            store.setAppActive(phase == .active)
            if phase == .background { store.appDidEnterBackground() }
        }
        #if os(macOS)
        .defaultSize(width: 940, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("开启新话题") { store.newChat() }.keyboardShortcut("n")
            }
        }
        #endif
        #if os(macOS)
        Settings {
            SettingsView(store: store)
        }
        #endif
    }
}
