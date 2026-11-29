import AppKit
import TermCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 開いているウィンドウ（閉じたら外す）
    private var controllers: [TerminalWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        SessionLog.compressOldDays()   // 前日までのログを圧縮
        newWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func newWindow(_ sender: Any?) {
        let c = TerminalWindowController()
        c.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        controllers.append(c)
        do { try c.open() } catch {
            NSAlert(error: error).runModal()
            c.window?.close()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { controllers.forEach { $0.shutdown() } }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "ShinTerm を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let shellItem = NSMenuItem()
        let shellMenu = NSMenu(title: "シェル")
        shellMenu.addItem(withTitle: "新規ウインドウ", action: #selector(newWindow(_:)), keyEquivalent: "n")
        shellMenu.addItem(.separator())
        shellMenu.addItem(withTitle: "ウインドウを閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        shellItem.submenu = shellMenu
        main.addItem(shellItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "コピー", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        editItem.submenu = editMenu
        main.addItem(editItem)

        // 「表示」メニュー：文字の大きさ。JIS キーボードでは「+」が Shift+; なので、⌘; と ⌘= でも大きくなるようにする
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "表示")
        viewMenu.addItem(withTitle: "標準サイズ", action: #selector(TerminalWindowController.makeTextStandardSize(_:)), keyEquivalent: "0")
        viewMenu.addItem(withTitle: "大きく", action: #selector(TerminalWindowController.makeTextBigger(_:)), keyEquivalent: "+")
        viewMenu.addItem(withTitle: "小さく", action: #selector(TerminalWindowController.makeTextSmaller(_:)), keyEquivalent: "-")
        for key in [";", "="] {
            let alt = NSMenuItem(title: "大きく", action: #selector(TerminalWindowController.makeTextBigger(_:)), keyEquivalent: key)
            alt.isHidden = true
            alt.allowsKeyEquivalentWhenHidden = true
            viewMenu.addItem(alt)
        }
        viewMenu.addItem(.separator())
        let themeItem = NSMenuItem(title: "テーマ", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: "テーマ")
        for (i, theme) in Theme.all.enumerated() {
            let item = NSMenuItem(title: theme.name, action: #selector(TerminalWindowController.selectTheme(_:)), keyEquivalent: "")
            item.tag = i
            themeMenu.addItem(item)
        }
        themeItem.submenu = themeMenu
        viewMenu.addItem(themeItem)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        // 「ウインドウ」メニュー：しまう・手前に表示と、開いているウインドウの一覧（macOS が自動で管理）
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "ウインドウ")
        windowMenu.addItem(withTitle: "しまう", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "すべてを手前に移動", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
