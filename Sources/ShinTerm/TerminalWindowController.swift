import AppKit
import TermCore

/// ウィンドウ 1 枚分。ウィンドウごとに中身（TerminalCore）とシェルを 1 つずつ持つ。
final class TerminalWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private let core: TerminalCore
    private let view: TerminalView
    private let log = SessionLog()
    /// ウィンドウが閉じたときに呼ばれる（アプリ側の一覧から外すため）
    var onClose: ((TerminalWindowController) -> Void)?

    /// 新しいウィンドウを少しずつずらして開くための位置
    private static var cascadePoint = NSPoint.zero

    // フォントの大きさ。最後に選んだ大きさを覚えておき、新しいウインドウでも使う
    static let fontSizes: [CGFloat] = [9, 10, 11, 12, 13, 14, 16, 18, 20, 22, 24, 28, 32, 36, 42, 48, 56, 64, 72]
    static let defaultFontSize: CGFloat = 14
    private static var savedFontSize: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: "fontSize"); return v > 0 ? CGFloat(v) : defaultFontSize }
        set { UserDefaults.standard.set(Double(newValue), forKey: "fontSize") }
    }

    init() {
        core = TerminalCore(cols: 80, rows: 24)
        view = TerminalView(core: core, fontSize: Self.savedFontSize)

        // 80×24 で開き、サイズ変更は 1 マス単位で
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.idealSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.contentResizeIncrements = NSSize(width: view.cellW, height: view.cellH)
        window.contentMinSize = view.size(cols: 20, rows: 5)
        window.title = "ShinTerm"
        window.backgroundColor = Self.nsColor(core.theme.background)
        window.contentView = view
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        if Self.cascadePoint == .zero {
            window.center()
            Self.cascadePoint = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        }
        Self.cascadePoint = window.cascadeTopLeft(from: Self.cascadePoint)

        core.onUpdate = { [weak self] in self?.refresh() }
        core.onBell = { NSSound.beep() }
        core.onLogLine = { [weak self] in self?.log.write($0) }
        core.onExit = { [weak self] in self?.window?.close() }   // シェルが終了したらウィンドウを閉じる
    }

    required init?(coder: NSCoder) { fatalError() }

    /// シェルを起動してウィンドウを出す
    func open() throws {
        try core.start()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
    }

    private func refresh() {
        view.needsDisplay = true
        let t = core.frame().title
        window?.title = (t.isEmpty ? "ShinTerm" : t) + " — \(core.cols)×\(core.rows)"
    }

    // MARK: - フォントの大きさ（⌘+ / ⌘- / ⌘0）

    @objc func makeTextBigger(_ sender: Any?) {
        if let next = Self.fontSizes.first(where: { $0 > view.fontSize }) { setFontSize(next) } else { NSSound.beep() }
    }

    @objc func makeTextSmaller(_ sender: Any?) {
        if let next = Self.fontSizes.last(where: { $0 < view.fontSize }) { setFontSize(next) } else { NSSound.beep() }
    }

    @objc func makeTextStandardSize(_ sender: Any?) { setFontSize(Self.defaultFontSize) }

    /// 文字を大きくしてもマス数（例 80×24）は保ち、ウインドウの方を大きくする。
    /// 画面に収まらなければ、収まるところまででマス数が減る。
    private func setFontSize(_ size: CGFloat) {
        guard let window, size != view.fontSize else { return }
        let cols = core.cols, rows = core.rows
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        view.setFont(size: size)
        Self.savedFontSize = size

        window.contentResizeIncrements = NSSize(width: view.cellW, height: view.cellH)
        window.contentMinSize = view.size(cols: 20, rows: 5)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: view.size(cols: cols, rows: rows)))
        frame.origin = NSPoint(x: topLeft.x, y: topLeft.y - frame.height)
        if let visible = window.screen?.visibleFrame {
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
            frame.origin.y = max(visible.minY, min(topLeft.y - frame.height, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true)
        view.setFrameSize(view.frame.size)   // 大きさが変わらなかった場合でも、マス数を計り直す
        refresh()
    }

    // MARK: - テーマ（ウインドウごと）

    /// メニューの tag にテーマの番号（Theme.all の位置）が入っている
    @objc func selectTheme(_ sender: NSMenuItem) {
        guard Theme.all.indices.contains(sender.tag) else { return }
        core.theme = Theme.all[sender.tag]
        window?.backgroundColor = Self.nsColor(core.theme.background)
    }

    /// 今のウインドウのテーマにチェックを付ける
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectTheme(_:)) {
            item.state = Theme.all.indices.contains(item.tag) && Theme.all[item.tag] == core.theme ? .on : .off
        }
        return true
    }

    private static func nsColor(_ c: RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    func windowWillClose(_ notification: Notification) {
        shutdown()
        onClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) { view.needsDisplay = true }
    func windowDidResignKey(_ notification: Notification) { view.needsDisplay = true }

    /// アプリ終了時に、まだ動いているシェルを止める
    func shutdown() {
        core.onExit = nil
        core.flushLog()   // 画面に残っている分もログに書き出す
        log.close()
        core.stop()       // シェルに SIGHUP を送って終了させる
    }
}
