import AppKit
import QuickFilesCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static let folders = FolderStore(initialFavorites: defaultFavorites)

    private static var defaultFavorites: [URL] {
        let manager = FileManager.default
        let standard: [FileManager.SearchPathDirectory] = [.desktopDirectory, .documentDirectory, .downloadsDirectory]
        return [manager.homeDirectoryForCurrentUser]
            + standard.compactMap { manager.urls(for: $0, in: .userDomainMask).first }
            + [URL(fileURLWithPath: "/Applications", isDirectory: true)]
    }

    private var windows: [MainWindowController] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = MainMenu.build()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { openWindow(session: Session.load()) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if windows.isEmpty { openWindow(session: Session.load()) }
        return true
    }

    /// Folders dropped on the Dock icon or opened with `open -a QuickFiles <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        if windows.isEmpty { openWindow(session: Session.load()) }
        let controller = currentWindow ?? windows[0]
        for url in urls where url.isFileURL { controller.reveal(url) }
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard OperationRunner.shared.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "文件操作还没有完成，确定要退出吗？"
        alert.informativeText = "现在退出会取消还没有完成的部分，已经完成的会保留。"
        alert.addButton(withTitle: "继续操作")
        alert.addButton(withTitle: "退出")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // Let the running operation remove its unfinished copy first.
        OperationRunner.shared.cancel()
        OperationRunner.shared.whenIdle { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    private var currentWindow: MainWindowController? {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? MainWindowController
    }

    private func openWindow(session: Session) {
        let controller = MainWindowController(session: session)
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        if let previous = windows.last?.window, let window = controller.window {
            window.setFrameTopLeftPoint(NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - 24))
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.focusList()
    }

    @objc func newWindow(_ sender: Any?) {
        let folder = currentWindow?.activePane.folder ?? FileManager.default.homeDirectoryForCurrentUser
        openWindow(session: Session(folder: folder))
    }

    @objc func clearRecents(_ sender: Any?) { Self.folders.clearRecents() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(clearRecents(_:)) ? !Self.folders.recents.isEmpty : true
    }
}

/// The tabs and panes of a window, remembered between launches.
struct Session: Codable {
    struct Pane: Codable {
        var tabs: [String]
        var activeTab: Int
    }

    var panes: [Pane]
    var activePane: Int

    init(panes: [Pane], activePane: Int) {
        self.panes = panes
        self.activePane = activePane
    }

    init(folder: URL) {
        self.init(panes: [Pane(tabs: [folder.path], activeTab: 0)], activePane: 0)
    }

    static func load() -> Session {
        if let data = UserDefaults.standard.data(forKey: "session"),
           let session = try? JSONDecoder().decode(Session.self, from: data),
           !session.panes.isEmpty, session.panes.allSatisfy({ !$0.tabs.isEmpty }) {
            return session
        }
        return Session(folder: FileManager.default.homeDirectoryForCurrentUser)
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "session")
    }
}
