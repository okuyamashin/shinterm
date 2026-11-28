import AppKit
import TermCore

/// 表示側 A。Frame のマス目を描くことと、キー入力を Input にして中身へ渡すことだけをする。
/// 文字の幅や色の判断はしない（すべて Frame に書いてある）。
final class TerminalView: NSView, NSTextInputClient {
    private let core: TerminalCore
    private var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var boldFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
    private(set) var fontSize: CGFloat = 14
    private(set) var cellW: CGFloat = 8
    private(set) var cellH: CGFloat = 16
    private var ascent: CGFloat = 12
    let pad: CGFloat = 8

    private var marked = ""            // 日本語入力の変換中の文字
    private var scrollAccum: CGFloat = 0

    init(core: TerminalCore, fontSize: CGFloat = 14) {
        self.core = core
        super.init(frame: .zero)
        setFont(size: fontSize)
        setFrameSize(idealSize)
    }

    /// フォントの大きさを変え、マスの大きさを計り直す。マス数は変えない（ウィンドウ側が大きさを合わせる）。
    func setFont(size: CGFloat) {
        fontSize = size
        font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        boldFont = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        // マスの幅は半角 1 文字の送り幅。全角は必ずこの 2 倍の位置に置く。
        cellW = ("M" as NSString).size(withAttributes: [.font: font]).width
        let ct = font as CTFont
        ascent = CTFontGetAscent(ct)
        cellH = ceil(CTFontGetAscent(ct) + CTFontGetDescent(ct) + CTFontGetLeading(ct)) + 2
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var idealSize: NSSize { size(cols: core.cols, rows: core.rows) }

    func size(cols: Int, rows: Int) -> NSSize {
        NSSize(width: pad * 2 + CGFloat(cols) * cellW, height: pad * 2 + CGFloat(rows) * cellH)
    }

    /// ビューの大きさが変わったら、入るだけのマス数を中身に伝える
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let cols = max(2, Int((newSize.width - pad * 2) / cellW + 0.01))
        let rows = max(1, Int((newSize.height - pad * 2) / cellH + 0.01))
        if cols != core.cols || rows != core.rows {
            core.send(.resize(cols: cols, rows: rows))
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    // MARK: - 描画

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = core.frame()
        ctx.setFillColor(cg(f.defaultBackground))
        ctx.fill(bounds)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)   // 上下反転した座標系で文字を正立させる

        for y in 0..<f.rows {
            let top = pad + CGFloat(y) * cellH
            // 1) 背景
            for x in 0..<f.cols {
                let c = f.cell(x: x, y: y)
                guard c.width > 0, c.bg != f.defaultBackground else { continue }
                ctx.setFillColor(cg(c.bg))
                ctx.fill(CGRect(x: pad + CGFloat(x) * cellW, y: top, width: CGFloat(c.width) * cellW, height: cellH))
            }
            // 2) 文字。半角英数は同じ見た目が続く間まとめて描き、それ以外は 1 マスずつ座標を指定して置く
            var runStart = -1
            var run = ""
            func flush() {
                if runStart >= 0 { drawText(run, x: runStart, top: top, cell: f.cell(x: runStart, y: y), ctx: ctx) }
                runStart = -1
                run = ""
            }
            for x in 0..<f.cols {
                let c = f.cell(x: x, y: y)
                if c.width == 0 { continue }
                if c.width == 1 && c.text.utf8.count == 1 {
                    if runStart >= 0, sameLook(f.cell(x: runStart, y: y), c) { run += c.text }
                    else { flush(); runStart = x; run = c.text }
                } else {
                    flush()
                    drawText(c.text, x: x, top: top, cell: c, ctx: ctx)
                }
            }
            flush()
        }

        drawCursorAndMarkedText(f, ctx: ctx)
    }

    private func sameLook(_ a: Cell, _ b: Cell) -> Bool {
        a.fg == b.fg && a.bold == b.bold && a.underline == b.underline
    }

    private func drawText(_ s: String, x: Int, top: CGFloat, cell: Cell, color: RGB? = nil, ctx: CGContext) {
        let left = pad + CGFloat(x) * cellW
        if cell.underline {
            ctx.setFillColor(cg(color ?? cell.fg))
            ctx.fill(CGRect(x: left, y: top + ascent + 2, width: CGFloat(s.count) * cellW, height: 1))
        }
        if s.allSatisfy({ $0 == " " }) { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: cell.bold ? boldFont : font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(color ?? cell.fg),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        var dx: CGFloat = 0
        if cell.width == 2 {
            // 和文フォントの字幅は 2 マスちょうどではないので、2 マスの中央に置く
            let glyphW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            dx = max(0, (2 * cellW - glyphW) / 2)
        }
        ctx.textPosition = CGPoint(x: left + dx, y: top + ascent + 1)
        CTLineDraw(line, ctx)
    }

    private func drawCursorAndMarkedText(_ f: Frame, ctx: CGContext) {
        guard let cur = f.cursor else { return }
        let left = pad + CGFloat(cur.x) * cellW
        let top = pad + CGFloat(cur.y) * cellH
        let cursorColor = f.cursorColor

        if !marked.isEmpty {
            // 変換中の文字：カーソル位置から、下線付きで重ねて描く（幅は表示側の目安でよい）
            let w = CGFloat(marked.unicodeScalars.reduce(0) { $0 + ($1.value < 0x7F ? 1 : 2) }) * cellW
            ctx.setFillColor(cg(f.defaultBackground))
            ctx.fill(CGRect(x: left, y: top, width: w, height: cellH))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(f.defaultForeground),
            ]
            ctx.textPosition = CGPoint(x: left, y: top + ascent + 1)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: marked, attributes: attrs)), ctx)
            ctx.setFillColor(cg(f.defaultForeground))
            ctx.fill(CGRect(x: left, y: top + cellH - 2, width: w, height: 1))
            return
        }

        let cell = f.cell(x: cur.x, y: cur.y)
        let rect = CGRect(x: left, y: top, width: CGFloat(max(1, cell.width)) * cellW, height: cellH)
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        if focused {
            ctx.setFillColor(cg(cursorColor))
            ctx.fill(rect)
            if cell.width > 0 { drawText(cell.text, x: cur.x, top: top, cell: cell, color: f.defaultBackground, ctx: ctx) }
        } else {
            ctx.setStrokeColor(cg(cursorColor))
            ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    private func cg(_ c: RGB) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    // MARK: - キー入力 → Input

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) { return }

        if !hasMarkedText() {
            // Ctrl+文字（Ctrl+C など）は日本語入力に渡さず直接送る
            if mods.contains(.control), let ch = event.charactersIgnoringModifiers?.first,
               ch.unicodeScalars.first.map({ $0.value < 0xF700 }) == true {
                core.send(.key(.char(ch), modifiers(mods)))
                return
            }
            // ファンクションキー（変換中は日本語入力が F6〜F10 を使うので、変換中でないときだけ）
            if let fk = functionKey(event) {
                core.send(.key(fk, modifiers(mods)))
                return
            }
        }
        // それ以外は日本語入力の仕組みに通す → insertText / setMarkedText / doCommand が呼ばれる
        interpretKeyEvents([event])
    }

    private func modifiers(_ m: NSEvent.ModifierFlags) -> Modifiers {
        var r: Modifiers = []
        if m.contains(.shift) { r.insert(.shift) }
        if m.contains(.option) { r.insert(.alt) }
        if m.contains(.control) { r.insert(.ctrl) }
        return r
    }

    private func functionKey(_ e: NSEvent) -> Key? {
        guard let u = e.charactersIgnoringModifiers?.unicodeScalars.first?.value,
              u >= 0xF704, u <= 0xF70F else { return nil }   // NSF1FunctionKey 〜 NSF12FunctionKey
        return .function(Int(u - 0xF704) + 1)
    }

    /// 日本語入力から「コマンド」として届くキー（↑, Enter, BS など）
    override func doCommand(by selector: Selector) {
        let k: Key?
        var m: Modifiers = []
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)): k = .enter
        case #selector(insertTab(_:)): k = .tab
        case #selector(insertBacktab(_:)): k = .tab; m = .shift
        case #selector(deleteBackward(_:)): k = .backspace
        case #selector(deleteWordBackward(_:)): k = .backspace; m = .alt
        case #selector(deleteForward(_:)): k = .forwardDelete
        case #selector(cancelOperation(_:)): k = .escape
        case #selector(moveUp(_:)): k = .up
        case #selector(moveDown(_:)): k = .down
        case #selector(moveLeft(_:)): k = .left
        case #selector(moveRight(_:)): k = .right
        case #selector(moveWordLeft(_:)): k = .char("b"); m = .alt
        case #selector(moveWordRight(_:)): k = .char("f"); m = .alt
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)): k = .char("a"); m = .ctrl
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)): k = .char("e"); m = .ctrl
        case #selector(scrollToBeginningOfDocument(_:)), #selector(moveToBeginningOfDocument(_:)): k = .home
        case #selector(scrollToEndOfDocument(_:)), #selector(moveToEndOfDocument(_:)): k = .end
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): k = .pageUp
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): k = .pageDown
        default: k = nil
        }
        if let k { core.send(.key(k, m)) }
    }

    override func scrollWheel(with event: NSEvent) {
        var dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { dy *= cellH }
        scrollAccum += dy
        let lines = Int(scrollAccum / cellH)
        if lines != 0 {
            scrollAccum -= CGFloat(lines) * cellH
            core.send(.scroll(lines: lines))
        }
    }

    // MARK: - マウス → 範囲選択（どこが選択されているかは中身が覚える）

    private func cellAt(_ event: NSEvent) -> (x: Int, y: Int) {
        let p = convert(event.locationInWindow, from: nil)
        let x = Int(floor((p.x - pad) / cellW))
        let y = Int(floor((p.y - pad) / cellH))
        return (max(0, min(core.cols - 1, x)), y)   // y は画面外もそのまま（ドラッグ中の自動スクロール用）
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let c = cellAt(event)
        switch event.clickCount {
        case 2: core.send(.selectWord(x: c.x, y: c.y))
        case 3: core.send(.selectLine(y: c.y))
        default: core.send(.selectStart(x: c.x, y: c.y))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard event.clickCount <= 1 else { return }
        let c = cellAt(event)
        // 画面の上下にはみ出してドラッグしたら、過去ログをスクロールしながら選択を広げる
        if c.y < 0 { core.send(.scroll(lines: 1)) }
        if c.y >= core.rows { core.send(.scroll(lines: -1)) }
        core.send(.selectExtend(x: c.x, y: c.y))
    }

    @objc func copy(_ sender: Any?) {
        guard let s = core.selectedText(), !s.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) { core.send(.paste(s)) }
    }

    // MARK: - NSTextInputClient（日本語入力との受け渡し）

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = ""
        if !s.isEmpty { core.send(.text(s)) }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        needsDisplay = true
    }

    func unmarkText() { marked = ""; needsDisplay = true }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: (marked as NSString).length)
    }
    func selectedRange() -> NSRange { NSRange(location: (marked as NSString).length, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// 変換候補ウィンドウを出す位置（カーソルの真下）
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cur = core.frame().cursor ?? Cursor(x: 0, y: 0)
        let r = NSRect(x: pad + CGFloat(cur.x) * cellW, y: pad + CGFloat(cur.y) * cellH, width: cellW, height: cellH)
        guard let window else { return .zero }
        return window.convertToScreen(convert(r, to: nil))
    }
}
