import Foundation
import CPty

/// 中身の本体。シェルを起動し、出力を仮想画面に反映し、Frame を作り、Input を受け付ける。
/// すべてメインスレッドで使う前提。
public final class TerminalCore {
    public private(set) var cols: Int
    public private(set) var rows: Int

    /// 画面が変わったときに呼ばれる。表示側はここで再描画を予約する。
    public var onUpdate: (() -> Void)?
    /// シェルが終了したときに呼ばれる。
    public var onExit: (() -> Void)?
    public var onBell: (() -> Void)?
    /// 画面から過去ログへ流れた行を、色を除いた文字だけで 1 行ずつ渡す（ログ保存用）。
    /// 自動で折り返された行はつなげて 1 行にする。全画面アプリ（vim など）の画面は含まない。
    public var onLogLine: ((String) -> Void)? {
        get { screen.onLogLine }
        set { screen.onLogLine = newValue }
    }

    /// 画面に残っている行も含め、まだ onLogLine に渡していない行をすべて渡す（閉じる前に呼ぶ）
    public func flushLog() { screen.flushLog() }

    private let screen: Screen
    private var fd: Int32 = -1
    private var pid: pid_t = 0
    private var source: DispatchSourceRead?
    private var readBuffer = [UInt8](repeating: 0, count: 65536)
    private var scrollOffset = 0   // 過去ログを何行さかのぼって見ているか

    /// 選択範囲の位置（通し行番号と列）。行番号は過去ログを含めた通し番号なので、スクロールしても文字に付いていく
    struct Pos: Comparable {
        var line: Int, col: Int
        static func < (a: Pos, b: Pos) -> Bool { (a.line, a.col) < (b.line, b.col) }
    }
    private var selAnchor: Pos?
    private var selHead: Pos?

    /// 色の表。変えると次の描画から反映される（ウインドウごとに別のテーマにできる）
    public var theme: Theme = .standard {
        didSet { if theme != oldValue { onUpdate?() } }
    }


    public init(cols: Int = 80, rows: Int = 24, ambiguousIsWide: Bool = false) {
        self.cols = cols
        self.rows = rows
        screen = Screen(cols: cols, rows: rows)
        screen.ambiguousIsWide = ambiguousIsWide
        screen.onResponse = { [weak self] in self?.write($0) }
        screen.onBell = { [weak self] in self?.onBell?() }
    }

    deinit { stop() }

    // MARK: - シェルの起動と停止

    public func start() throws {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let argv0 = "-" + (shell as NSString).lastPathComponent   // 先頭の "-" でログインシェルになる
        var childPid: pid_t = 0
        let master = cpty_spawn(shell, argv0, UInt16(rows), UInt16(cols), &childPid)
        guard master >= 0 else { throw NSError(domain: "TermCore", code: Int(errno)) }
        fd = master
        pid = childPid

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in self?.readAvailable() }
        src.resume()
        source = src
    }

    public func stop() {
        source?.cancel()
        source = nil
        guard fd >= 0 else { return }
        kill(pid, SIGHUP)
        close(fd)
        fd = -1
        let p = pid
        DispatchQueue.global().async { var st: Int32 = 0; waitpid(p, &st, 0) }  // ゾンビを残さない
    }

    private func readAvailable() {
        let n = readBuffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n > 0 {
            feed(readBuffer[0..<n])
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            stop()
            onExit?()
        }
    }

    /// シェルを通さずにバイト列を直接流し込む（動作確認用）
    public func feed<C: Collection>(_ bytes: C) where C.Element == UInt8 {
        let before = screen.scrollback.count
        screen.feed(bytes)
        if scrollOffset > 0 {
            // 過去ログを見ている間は、新しい出力が来ても見ている位置を動かさない
            scrollOffset = min(screen.scrollback.count, scrollOffset + screen.scrollback.count - before)
        }
        onUpdate?()
    }

    private func write(_ bytes: [UInt8]) {
        guard fd >= 0 else { return }
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { if errno == EINTR || errno == EAGAIN { continue }; return }
            off += n
        }
    }

    // MARK: - 出力：Frame

    public func frame() -> Frame {
        let sb = screen.scrollback
        let offset = screen.isAltScreen ? 0 : min(scrollOffset, sb.count)
        var cells: [Cell] = []
        cells.reserveCapacity(cols * rows)
        let sel = selectionRange()
        for y in 0..<rows {
            let i = sb.count - offset + y
            let line = i < sb.count ? sb[i] : screen.lines[i - sb.count]
            let g = screen.scrollbackTrimmed + i
            for x in 0..<cols {
                var c = x < line.count ? resolve(line[x]) : resolve(VCell())
                if let sel, isSelected(g, x, line, sel) {
                    c.selected = true
                    c.bg = theme.selection
                }
                cells.append(c)
            }
        }
        let cursor = (offset == 0 && screen.cursorVisible) ? Cursor(x: screen.cx, y: screen.cy) : nil
        return Frame(cols: cols, rows: rows, cells: cells, cursor: cursor,
                     title: screen.title, defaultForeground: theme.foreground,
                     defaultBackground: theme.background, cursorColor: theme.cursor)
    }

    private func resolve(_ c: VCell) -> Cell {
        let a = c.attr
        var fg = color(a.fg) ?? theme.foreground
        var bg = color(a.bg) ?? theme.background
        if a.inverse { swap(&fg, &bg) }
        if a.dim { fg = RGB(fg.r / 2 + bg.r / 2, fg.g / 2 + bg.g / 2, fg.b / 2 + bg.b / 2) }
        return Cell(text: c.width == 0 ? "" : c.text, width: Int(c.width),
                    fg: fg, bg: bg, bold: a.bold, underline: a.underline, selected: false)
    }

    private func color(_ c: TermColor) -> RGB? {
        switch c {
        case .default: return nil
        case .index(let i): return i < 16 ? theme.ansi[Int(i)] : Self.cube[Int(i) - 16]
        case .rgb(let r, let g, let b): return RGB(r, g, b)
        }
    }

    /// 256 色表の 16〜255 番（6×6×6 の色立方体と 24 段階の灰色）。テーマでは変わらない
    private static let cube: [RGB] = {
        var p: [RGB] = []
        let steps: [UInt8] = [0, 95, 135, 175, 215, 255]
        for r in steps { for g in steps { for b in steps { p.append(RGB(r, g, b)) } } }
        for i in 0..<24 { let v = UInt8(8 + i * 10); p.append(RGB(v, v, v)) }
        return p
    }()

    // MARK: - 入力：Input

    public func send(_ input: Input) {
        switch input {
        case .selectStart(let x, let y):
            selAnchor = pos(x, y); selHead = nil; onUpdate?(); return
        case .selectExtend(let x, let y):
            if selAnchor != nil { selHead = pos(x, y); onUpdate?() }
            return
        case .selectWord(let x, let y):
            selectWord(pos(x, y)); onUpdate?(); return
        case .selectLine(let y):
            let p = pos(0, y)
            selAnchor = Pos(line: p.line, col: 0); selHead = Pos(line: p.line, col: cols - 1); onUpdate?(); return
        case .selectClear:
            selAnchor = nil; selHead = nil; onUpdate?(); return
        case .resize(let c, let r):
            resize(cols: c, rows: r); return
        case .scroll(let lines):
            if screen.isAltScreen {
                // 全画面アプリ（less, vim）では ↑↓ キーとして送る
                let k: Key = lines > 0 ? .up : .down
                for _ in 0..<abs(lines) { write(encode(k, [])) }
            } else {
                let new = max(0, min(screen.scrollback.count, scrollOffset + lines))
                if new != scrollOffset { scrollOffset = new; onUpdate?() }
            }
            return
        default:
            break
        }

        // 入力があったら最新の画面に戻る
        if scrollOffset != 0 { scrollOffset = 0; onUpdate?() }

        switch input {
        case .text(let s):
            write(Array(s.utf8))
        case .key(let k, let m):
            write(encode(k, m))
        case .paste(let s):
            let normalized = s.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
            var bytes = Array(normalized.utf8)
            if screen.bracketedPaste { bytes = Array("\u{1B}[200~".utf8) + bytes + Array("\u{1B}[201~".utf8) }
            write(bytes)
        default:
            break
        }
    }

    // MARK: - サイズ変更

    private func resize(cols c: Int, rows r: Int) {
        let c = max(2, c), r = max(1, r)
        guard c != cols || r != rows else { return }
        screen.resize(cols: c, rows: r)
        // 折り返し直しで行の位置が変わるので、選択は解除する
        selAnchor = nil
        selHead = nil
        cols = c
        rows = r
        scrollOffset = min(scrollOffset, screen.scrollback.count)
        if fd >= 0 { cpty_resize(fd, UInt16(r), UInt16(c)) }   // カーネル経由でシェルに SIGWINCH が届く
        onUpdate?()
    }

    // MARK: - 範囲選択

    /// 見えている画面のマス座標 → 通し行番号の位置
    private func pos(_ x: Int, _ y: Int) -> Pos {
        let offset = screen.isAltScreen ? 0 : min(scrollOffset, screen.scrollback.count)
        let y = max(0, min(rows - 1, y))
        return Pos(line: screen.scrollbackTrimmed + screen.scrollback.count - offset + y, col: max(0, min(cols - 1, x)))
    }

    /// 通し行番号 → 行の中身（もう捨てた行なら nil）
    private func line(_ g: Int) -> [VCell]? {
        let i = g - screen.scrollbackTrimmed
        let sb = screen.scrollback
        if i < 0 { return nil }
        if i < sb.count { return sb[i] }
        if i - sb.count < rows { return screen.lines[i - sb.count] }
        return nil
    }

    private func selectionRange() -> (Pos, Pos)? {
        guard let a = selAnchor, let h = selHead else { return nil }
        return a <= h ? (a, h) : (h, a)
    }

    /// 全角文字は左右どちらの半分にかかっても、2 マスとも選択扱いにする
    private func isSelected(_ g: Int, _ x: Int, _ line: [VCell], _ r: (Pos, Pos)) -> Bool {
        var lo = x, hi = x
        if x < line.count {
            if line[x].width == 0 && x > 0 { lo = x - 1 }
            if line[x].width == 2 { hi = x + 1 }
        }
        return Pos(line: g, col: hi) >= r.0 && Pos(line: g, col: lo) <= r.1
    }

    private func selectWord(_ p: Pos) {
        // 単語の種類。0 = 空白, 1 = 半角の語, 2 = 全角の語, 3 以上 = 記号（1 文字ずつ）, nil = 行末の詰め物
        func kind(_ q: Pos) -> Int? {
            guard let l = line(q.line), q.col < l.count else { return 0 }
            var c = q.col
            if l[c].width == 0 && c > 0 { c -= 1 }
            let t = l[c].text
            if t.isEmpty { return nil }
            if t == " " { return 0 }
            guard let u = t.unicodeScalars.first else { return 0 }
            if u.properties.isAlphabetic || u == "_" || u == "-" || u == "." || u == "/" { return l[c].width == 2 ? 2 : 1 }
            return 3 + Int(u.value)
        }
        // 1 マス前／後ろ。自動で折り返された行なら、行をまたいで進む
        func prev(_ q: Pos) -> Pos? {
            if q.col > 0 { return Pos(line: q.line, col: q.col - 1) }
            guard let l = line(q.line - 1), l.last?.wrapsToNext == true else { return nil }
            return Pos(line: q.line - 1, col: l.count - 1)
        }
        func next(_ q: Pos) -> Pos? {
            guard let l = line(q.line) else { return nil }
            if q.col < l.count - 1 { return Pos(line: q.line, col: q.col + 1) }
            guard l.last?.wrapsToNext == true, line(q.line + 1) != nil else { return nil }
            return Pos(line: q.line + 1, col: 0)
        }
        guard let k = kind(p), k == 1 || k == 2 else {
            selAnchor = p; selHead = p   // 空白や記号は 1 マスだけ
            return
        }
        // 詰め物は飛ばし、同じ種類が続く限り広げる
        func extend(_ start: Pos, _ step: (Pos) -> Pos?) -> Pos {
            var edge = start, q = start
            while let n = step(q) {
                let kn = kind(n)
                if kn == nil { q = n; continue }
                if kn != k { break }
                q = n; edge = n
            }
            return edge
        }
        selAnchor = extend(p, prev)
        selHead = extend(p, next)
    }

    /// 選択中の文字列。折り返された行はつなげ、行末の空白は取り除く。
    public func selectedText() -> String? {
        guard let (s, e) = selectionRange() else { return nil }
        var out = ""
        for g in s.line...e.line {
            guard let l = line(g) else { continue }
            let from = g == s.line ? s.col : 0
            let to = min(l.count - 1, g == e.line ? e.col : l.count - 1)
            var text = ""
            if from <= to {
                var c = from
                if l[c].width == 0 && c > 0 { c -= 1 }
                while c <= to {
                    if l[c].width > 0 { text += l[c].text }
                    c += 1
                }
            }
            let wraps = l.last?.wrapsToNext == true && g != e.line
            if wraps {
                out += text
            } else {
                while text.hasSuffix(" ") { text.removeLast() }
                out += text
                if g != e.line { out += "\n" }
            }
        }
        return out
    }

    /// キーをシェルに送るバイト列にする。モード（アプリケーションカーソルなど）は中身だけが知っている。
    func encode(_ key: Key, _ mods: Modifiers) -> [UInt8] {
        let esc: UInt8 = 0x1B
        let modParam = 1 + (mods.contains(.shift) ? 1 : 0) + (mods.contains(.alt) ? 2 : 0) + (mods.contains(.ctrl) ? 4 : 0)

        func cursorKey(_ c: Character) -> [UInt8] {
            if modParam > 1 { return Array("\u{1B}[1;\(modParam)\(c)".utf8) }
            return Array((screen.appCursorKeys ? "\u{1B}O" : "\u{1B}[").utf8) + Array(String(c).utf8)
        }
        func tilde(_ n: Int) -> [UInt8] {
            Array((modParam > 1 ? "\u{1B}[\(n);\(modParam)~" : "\u{1B}[\(n)~").utf8)
        }
        let altPrefix: [UInt8] = mods.contains(.alt) ? [esc] : []

        switch key {
        case .up: return cursorKey("A")
        case .down: return cursorKey("B")
        case .right: return cursorKey("C")
        case .left: return cursorKey("D")
        case .home: return cursorKey("H")
        case .end: return cursorKey("F")
        case .insert: return tilde(2)
        case .forwardDelete: return tilde(3)
        case .pageUp: return tilde(5)
        case .pageDown: return tilde(6)
        case .enter: return altPrefix + [0x0D]
        case .tab: return mods.contains(.shift) ? Array("\u{1B}[Z".utf8) : altPrefix + [0x09]
        case .backspace: return altPrefix + [mods.contains(.ctrl) ? 0x08 : 0x7F]
        case .escape: return [esc]
        case .function(let n):
            switch n {
            case 1...4: return Array("\u{1B}O".utf8) + [UInt8(0x50 + n - 1)]   // P Q R S
            case 5: return tilde(15)
            case 6...10: return tilde(n + 11)    // 17〜21
            case 11, 12: return tilde(n + 12)    // 23, 24
            default: return []
            }
        case .char(let ch):
            var bytes = Array(String(ch).utf8)
            if mods.contains(.ctrl), let u = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
                switch u.value {
                case 0x61...0x7A: bytes = [UInt8(u.value - 0x60)]        // a〜z → 1〜26
                case 0x40...0x5F: bytes = [UInt8(u.value - 0x40)]        // @ A〜Z [ \ ] ^ _
                case 0x20, 0x32: bytes = [0x00]                          // Space, 2
                case 0x36: bytes = [0x1E]                                // 6
                case 0x2D, 0x2F: bytes = [0x1F]                          // - /
                case 0x3F: bytes = [0x7F]                                // ?
                default: break
                }
            }
            return altPrefix + bytes
        }
    }
}
