import AppKit
import TermCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var core: TerminalCore!
    private var view: TerminalView!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        core = TerminalCore(cols: 80, rows: 24)
        view = TerminalView(core: core)

        // 80×24 で開き、サイズ変更は 1 マス単位で
        window = NSWindow(contentRect: NSRect(origin: .zero, size: view.idealSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.contentResizeIncrements = NSSize(width: view.cellW, height: view.cellH)
        window.contentMinSize = view.size(cols: 20, rows: 5)
        window.title = "ShinTerm"
        window.contentView = view
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)

        core.onUpdate = { [weak self] in
            guard let self else { return }
            self.view.needsDisplay = true
            let t = self.core.frame().title
            let size = "\(self.core.cols)×\(self.core.rows)"
            self.window.title = (t.isEmpty ? "ShinTerm" : t) + " — " + size
        }
        core.onBell = { NSSound.beep() }
        core.onExit = { NSApp.terminate(nil) }

        do { try core.start() } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { core?.stop() }
    func windowDidBecomeKey(_ notification: Notification) { view.needsDisplay = true }
    func windowDidResignKey(_ notification: Notification) { view.needsDisplay = true }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "ShinTerm を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "コピー", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        editItem.submenu = editMenu
        main.addItem(editItem)

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
