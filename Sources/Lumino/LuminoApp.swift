import SwiftUI
import AppKit

final class LuminoAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var store: AppStore? {
        didSet { drainOpenRequests() }
    }
    @MainActor private var pendingFiles: [URL] = []

    @MainActor private func drainOpenRequests() {
        guard let store, !pendingFiles.isEmpty else { return }
        let files = pendingFiles
        pendingFiles.removeAll()
        store.playLocalFiles(files)
    }
    private var waitingForReports = false

    @MainActor private func finishTermination(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NotificationCenter.default.post(name: AppStore.finishingPlayback, object: nil)
        guard let tail = store?.pendingReport else { return .terminateNow }
        waitingForReports = true
        let reply: @MainActor () -> Void = { [weak self] in
            guard let self, self.waitingForReports else { return }
            self.waitingForReports = false
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            await tail.value
            reply()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            reply()
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if waitingForReports { return .terminateLater }
            while let store {
                do {
                    NotificationCenter.default.post(name: AppStore.checkpointPlayback, object: nil)
                    try store.flushSavesSync()
                    break
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "无法完成配置保存"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "重试")
                    alert.addButton(withTitle: "取消退出")
                    alert.addButton(withTitle: "仍然退出")
                    switch alert.runModal() {
                    case .alertFirstButtonReturn: continue
                    case .alertThirdButtonReturn: return finishTermination(sender)
                    default: return .terminateCancel
                    }
                }
            }
            return finishTermination(sender)
        }
    }

    @MainActor func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        application(sender, open: [URL(fileURLWithPath: filename)])
        return true
    }

    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        enqueueFiles(urls)
    }

    @MainActor func enqueueFiles(_ urls: [URL]) {
        pendingFiles.append(contentsOf: urls.filter { $0.isFileURL })
        DispatchQueue.main.async { [weak self] in self?.drainOpenRequests() }
    }
}

#if !LUMINO_CHECKS && !LUMINO_RENDER_CHECKS
@main
#endif
struct LuminoApp: App {
    @NSApplicationDelegateAdaptor(LuminoAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()

    var body: some Scene {
        Window("Lumino", id: "main") {
            MainShellView()
                .environmentObject(store)
                .frame(minWidth: 1020, minHeight: 660)
                .onAppear {
                    appDelegate.store = store
                    configureMainWindow()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开本地视频...") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK {
                        store.playLocalFiles(panel.urls)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("打开网络链接 / 直播流...") {
                    store.isOpenStreamSheetPresented = true
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }

    private func configureMainWindow() {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isMovableByWindowBackground = true
                window.styleMask.insert(.fullSizeContentView)
                window.backgroundColor = NSColor(red: 0.051, green: 0.051, blue: 0.059, alpha: 1.0)
            }
        }
    }
}
