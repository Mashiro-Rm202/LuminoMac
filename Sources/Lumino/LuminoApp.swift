import SwiftUI
import AppKit

final class LuminoAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?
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

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        Task { @MainActor in
            store?.playLocalFile(url)
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        Task { @MainActor in
            store?.playLocalFile(first)
        }
    }
}

@main
struct LuminoApp: App {
    @NSApplicationDelegateAdaptor(LuminoAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup("Lumino") {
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
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        store.playLocalFile(url)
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
