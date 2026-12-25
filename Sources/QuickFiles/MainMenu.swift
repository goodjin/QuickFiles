import AppKit
import QuickFilesCore

enum MainMenu {
    private typealias Window = MainWindowController

    static func build() -> NSMenu {
        let main = NSMenu()
        for menu in [appMenu(), fileMenu(), editMenu(), viewMenu(), goMenu(), windowMenu()] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "QuickFiles")
        menu.add("关于 QuickFiles", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        menu.addItem(.separator())
        let services = NSMenu(title: "服务")
        menu.add("服务", nil).submenu = services
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        menu.add("隐藏 QuickFiles", #selector(NSApplication.hide(_:)), "h")
        menu.add("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        menu.add("全部显示", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        menu.add("退出 QuickFiles", #selector(NSApplication.terminate(_:)), "q")
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "文件")
        menu.add("新建文件", #selector(Window.newFile(_:)), "n", [.command, .option])
        menu.add("新建文件夹", #selector(Window.newFolder(_:)), "n", [.command, .shift])
        menu.add("用所选项目新建文件夹", #selector(Window.newFolderWithSelection(_:)), "n", [.command, .control])
        menu.add("新建标签页", #selector(Window.newTab(_:)), "t")
        menu.add("新建窗口", #selector(AppDelegate.newWindow(_:)), "n")
        menu.addItem(.separator())
        menu.add("打开", #selector(Window.openSelection(_:)), "o")
        menu.addHidden(#selector(Window.openSelection(_:)), .downArrow, [.command])
        menu.add("在新标签页中打开", #selector(Window.openInNewTab(_:)), "o", [.command, .shift])
        menu.add("快速查看", #selector(Window.quickLook(_:)), "y")
        menu.add("重命名", #selector(Window.renameSelection(_:)), .f2, [])
        menu.add("制作副本", #selector(Window.duplicateSelection(_:)), "d")
        menu.add("在访达中显示", #selector(Window.revealInFinder(_:)), "r", [.command, .option])
        menu.addItem(.separator())
        addDestinations(to: menu)
        menu.add("拷贝到另一栏", #selector(Window.copyToOtherPane(_:)), .f5, [])
        menu.add("移动到另一栏", #selector(Window.moveToOtherPane(_:)), .f6, [])
        menu.addItem(.separator())
        menu.add("移到废纸篓", #selector(Window.moveToTrash(_:)), "\u{8}")
        menu.addItem(.separator())
        menu.add("关闭标签页", #selector(Window.closeTab(_:)), "w")
        menu.add("关闭窗口", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "编辑")
        menu.add("撤销", #selector(BrowserWindow.undo(_:)), "z")
        menu.add("重做", #selector(BrowserWindow.redo(_:)), "z", [.command, .shift])
        menu.add("取消正在进行的文件操作", #selector(Window.cancelFileOperation(_:)), ".")
        menu.addItem(.separator())
        menu.add("剪切", #selector(NSText.cut(_:)), "x")
        menu.add("拷贝", #selector(NSText.copy(_:)), "c")
        menu.add("粘贴", #selector(NSText.paste(_:)), "v")
        menu.add("将项目移到这里", #selector(Window.pasteMoving(_:)), "v", [.command, .option])
        menu.add("拷贝路径", #selector(Window.copyPath(_:)), "c", [.command, .option])
        menu.add("全选", #selector(NSText.selectAll(_:)), "a")
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "显示")
        menu.add("双栏", #selector(Window.toggleDualPane(_:)), "\\")
        menu.add("切换到另一栏", #selector(Window.focusOtherPane(_:)), "\\", [.command, .option])
        menu.addItem(.separator())
        menu.add("预览", #selector(Window.togglePreview(_:)), "p", [.command, .shift])
        menu.add("预览源码", #selector(Window.togglePreviewSource(_:)), "u")
        menu.addItem(.separator())
        menu.add("显示隐藏文件", #selector(Window.toggleHiddenFiles(_:)), ".", [.command, .shift])
        menu.add("刷新", #selector(Window.refresh(_:)), "r")
        menu.addItem(.separator())
        menu.add("显示或隐藏边栏", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
        menu.add("全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        return menu
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: "前往")
        menu.add("上级文件夹", #selector(Window.goUp(_:)), .upArrow)
        menu.add("后退", #selector(Window.goBack(_:)), "[")
        menu.add("前进", #selector(Window.goForward(_:)), "]")
        menu.addItem(.separator())
        menu.add("输入路径或名称…", #selector(Window.editPath(_:)), "l")
        menu.addHidden(#selector(Window.editPath(_:)), "g", [.command, .shift])
        menu.addItem(.separator())
        menu.add("个人文件夹", #selector(Window.goHome(_:)), "h", [.command, .shift])
        menu.add("桌面", #selector(Window.goDesktop(_:)), "d", [.command, .shift])
        menu.add("下载", #selector(Window.goDownloads(_:)), "l", [.command, .option])
        menu.addItem(.separator())
        let favorites = NSMenu(title: "收藏的文件夹")
        favorites.delegate = FavoritesMenuDelegate.shared
        menu.add("收藏的文件夹", nil).submenu = favorites
        for number in 1...9 {
            menu.addHidden(#selector(Window.goToFavorite(_:)), "\(number)", [.command, .option]).tag = number - 1
        }
        let recents = NSMenu(title: "最近访问的文件夹")
        recents.delegate = RecentsMenuDelegate.shared
        menu.add("最近访问的文件夹", nil).submenu = recents
        menu.add("收藏当前文件夹", #selector(Window.toggleFavorite(_:)), "t", [.command, .control])
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "窗口")
        menu.add("最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
        menu.add("缩放", #selector(NSWindow.performZoom(_:)))
        menu.addItem(.separator())
        menu.add("下一个标签页", #selector(Window.nextTab(_:)), "\t", [.control])
        menu.add("上一个标签页", #selector(Window.previousTab(_:)), "\u{19}", [.control, .shift])
        for number in 1...9 {
            menu.addHidden(#selector(Window.selectTab(_:)), "\(number)", [.command]).tag = number - 1
        }
        menu.addItem(.separator())
        NSApp.windowsMenu = menu
        return menu
    }

    private static func addDestinations(to menu: NSMenu) {
        for (title, delegate) in [("拷贝到", DestinationMenuDelegate.copy), ("移动到", DestinationMenuDelegate.move)] {
            let destinations = NSMenu(title: title)
            destinations.delegate = delegate
            menu.add(title, nil).submenu = destinations
        }
    }

    /// The right-click menu of the file list.
    static func contextMenu(hasSelection: Bool) -> NSMenu {
        let menu = NSMenu()
        if hasSelection {
            menu.add("打开", #selector(Window.openSelection(_:)))
            menu.add("在新标签页中打开", #selector(Window.openInNewTab(_:)))
            menu.add("快速查看", #selector(Window.quickLook(_:)))
            menu.addItem(.separator())
            menu.add("剪切", #selector(NSText.cut(_:)))
            menu.add("拷贝", #selector(NSText.copy(_:)))
            menu.add("粘贴", #selector(NSText.paste(_:)))
            addDestinations(to: menu)
            menu.addItem(.separator())
            menu.add("用所选项目新建文件夹", #selector(Window.newFolderWithSelection(_:)))
            menu.add("重命名", #selector(Window.renameSelection(_:)))
            menu.add("制作副本", #selector(Window.duplicateSelection(_:)))
            menu.add("拷贝路径", #selector(Window.copyPath(_:)))
            menu.add("在访达中显示", #selector(Window.revealInFinder(_:)))
            menu.addItem(.separator())
            menu.add("移到废纸篓", #selector(Window.moveToTrash(_:)))
        } else {
            menu.add("新建文件", #selector(Window.newFile(_:)))
            menu.add("新建文件夹", #selector(Window.newFolder(_:)))
            menu.addItem(.separator())
            menu.add("粘贴", #selector(NSText.paste(_:)))
            menu.add("拷贝路径", #selector(Window.copyPath(_:)))
            menu.add("在访达中显示", #selector(Window.revealInFinder(_:)))
        }
        return menu
    }
}

/// Favorite and recent folders to send the selection to.
private final class DestinationMenuDelegate: NSObject, NSMenuDelegate {
    static let copy = DestinationMenuDelegate(#selector(MainWindowController.copyToFolder(_:)))
    static let move = DestinationMenuDelegate(#selector(MainWindowController.moveToFolder(_:)))
    private let action: Selector

    init(_ action: Selector) { self.action = action }

    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = AppDelegate.folders
        let current = (NSApp.mainWindow?.windowController as? MainWindowController)?.activePane.folder.path
        let recents = store.recents.filter { !store.isFavorite($0) }.prefix(8)
        for group in [store.favorites, Array(recents)] {
            let folders = group.filter { $0.path != current }
            for url in folders {
                let item = menu.add(url.displayName, action)
                item.representedObject = url
                item.image = url.icon(size: 16)
                item.toolTip = url.path
            }
            if !folders.isEmpty { menu.addItem(.separator()) }
        }
        menu.add("其他文件夹…", action)
    }
}

private final class FavoritesMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = FavoritesMenuDelegate()

    // The hidden items in the menu above handle the shortcuts; these only show them.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (index, url) in AppDelegate.folders.favorites.enumerated() {
            let item = menu.add(url.displayName, #selector(MainWindowController.goToFavorite(_:)),
                                index < 9 ? "\(index + 1)" : "", [.command, .option])
            item.tag = index
            item.image = url.icon(size: 16)
        }
    }
}

private final class RecentsMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = RecentsMenuDelegate()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in AppDelegate.folders.recents {
            let item = menu.add(url.abbreviatedPath, #selector(MainWindowController.goToRepresentedFolder(_:)))
            item.representedObject = url
            item.image = url.icon(size: 16)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.add("清除记录", #selector(AppDelegate.clearRecents(_:)))
    }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ key: String = "",
             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    /// An extra shortcut for an action, without a visible menu entry.
    @discardableResult
    func addHidden(_ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = add("", action, key, modifiers)
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }
}

extension String {
    static let upArrow = functionKey(NSUpArrowFunctionKey)
    static let downArrow = functionKey(NSDownArrowFunctionKey)
    static let f2 = functionKey(NSF2FunctionKey)
    static let f5 = functionKey(NSF5FunctionKey)
    static let f6 = functionKey(NSF6FunctionKey)

    private static func functionKey(_ code: Int) -> String { String(UnicodeScalar(UInt32(code))!) }
}

extension URL {
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }

    var displayName: String { FileManager.default.displayName(atPath: path) }

    func icon(size: CGFloat) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: size, height: size)
        return image
    }
}
