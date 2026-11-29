// 仮想画面と、シェルから届くバイト列の解析器（VT100 / xterm のサブセット）。
// ここは UI を一切知らない。

enum TermColor: Equatable {
    case `default`
    case index(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

struct Attr: Equatable {
    var fg: TermColor = .default
    var bg: TermColor = .default
    var bold = false
    var dim = false
    var underline = false
    var inverse = false
}

/// 内部用のマス
struct VCell {
    var text: String = " "
    var attr = Attr()
    var width: UInt8 = 1   // 0 = 全角文字の右半分
    /// 行末のマスにだけ意味がある：この行は自動で折り返されて次の行に続いている
    var wrapsToNext = false
}

@inline(__always) private func A(_ s: Unicode.Scalar) -> UInt8 { UInt8(truncatingIfNeeded: s.value) }

final class Screen {
    private(set) var cols: Int
    private(set) var rows: Int
    var ambiguousIsWide = false

    private(set) var lines: [[VCell]]
    private var savedPrimary: [[VCell]]?          // 全画面アプリ（vim など）使用中は通常画面をここに退避
    var isAltScreen: Bool { savedPrimary != nil }
    private(set) var scrollback: [[VCell]] = []
    /// 過去ログの先頭から捨てた行数。「通し行番号 = scrollbackTrimmed + 過去ログ内の位置」で行を一意に指せる
    private(set) var scrollbackTrimmed = 0
    let maxScrollback = 10_000

    private(set) var cx = 0
    private(set) var cy = 0
    private var attr = Attr()
    private var wrapPending = false                // 行末に書いた直後。次の文字で折り返す
    private var saved = (x: 0, y: 0, attr: Attr())
    private var scrollTop = 0
    private var scrollBottom: Int

    private(set) var appCursorKeys = false
    private(set) var cursorVisible = true
    private(set) var bracketedPaste = false
    private var autowrap = true
    private var lineDrawing = false                // ESC ( 0 の罫線文字セット
    private var lastPrinted: Unicode.Scalar?

    private(set) var title = ""
    var onResponse: (([UInt8]) -> Void)?           // 端末からシェルへの返答（カーソル位置の問い合わせなど）
    var onBell: (() -> Void)?
    /// 過去ログに入った行を、論理的な行（自動折り返しはつなげる）の文字だけで 1 行ずつ渡す（ログ保存用）
    var onLogLine: ((String) -> Void)?

    // ログ用の位置。行は「論理的な行の通し番号」で数えるので、リフローで物理的な行数が変わってもずれない
    private var logWritten = 0        // 書き出し済みの論理的な行の数
    private var logTrimmed = 0        // 過去ログの先頭から捨てた論理的な行の数
    private var logScanPhys = 0       // 過去ログのどこ（物理的な行）まで調べたか
    private var logScanLogical = 0    // そこまでで何番目の論理的な行にいるか
    private var logPartial = ""       // 調べ終えた所でまだ続いている論理的な行の文字

    private enum State { case ground, esc, escArg, csi, osc, oscEsc, dcs, dcsEsc }
    private var state = State.ground
    private var escArgFor: UInt8 = 0
    private var csiBuf: [UInt8] = []
    private var oscBuf: [UInt8] = []
    private var utf8Buf: [UInt8] = []
    private var utf8Need = 0

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        scrollBottom = rows - 1
        lines = Array(repeating: Array(repeating: VCell(), count: cols), count: rows)
    }

    // MARK: - 入口

    func feed<C: Collection>(_ bytes: C) where C.Element == UInt8 {
        for b in bytes { step(b) }
    }

    private func step(_ b: UInt8) {
        switch state {
        case .ground:
            ground(b)
        case .esc:
            escDispatch(b)
        case .escArg:
            if escArgFor == A("(") { lineDrawing = (b == A("0")) }
            state = .ground
        case .csi:
            if b >= 0x40 && b <= 0x7E { state = .ground; csiDispatch(b) }
            else if b == 0x1B { state = .esc }
            else if b < 0x20 { control(b) }
            else if csiBuf.count < 256 { csiBuf.append(b) }
        case .osc:
            if b == 0x07 { state = .ground; oscDispatch() }
            else if b == 0x1B { state = .oscEsc }
            else if oscBuf.count < 4096 { oscBuf.append(b) }
        case .oscEsc:
            oscDispatch()
            state = .ground
            if b != A("\\") { escDispatch(b) }
        case .dcs:
            if b == 0x07 { state = .ground } else if b == 0x1B { state = .dcsEsc }
        case .dcsEsc:
            state = b == A("\\") ? .ground : .dcs
        }
    }

    // MARK: - 通常文字と UTF-8

    private func ground(_ b: UInt8) {
        if utf8Need > 0 {
            if b & 0xC0 == 0x80 {
                utf8Buf.append(b)
                utf8Need -= 1
                if utf8Need == 0 {
                    for s in String(decoding: utf8Buf, as: UTF8.self).unicodeScalars { put(s) }
                    utf8Buf.removeAll(keepingCapacity: true)
                }
                return
            }
            // 途中で壊れた UTF-8
            utf8Buf.removeAll(keepingCapacity: true)
            utf8Need = 0
            put("\u{FFFD}")
        }
        switch b {
        case 0x00..<0x20, 0x7F: control(b)
        case 0x20..<0x80: put(Unicode.Scalar(b))
        case 0xC2...0xDF: utf8Buf = [b]; utf8Need = 1
        case 0xE0...0xEF: utf8Buf = [b]; utf8Need = 2
        case 0xF0...0xF4: utf8Buf = [b]; utf8Need = 3
        default: put("\u{FFFD}")
        }
    }

    private func blank() -> VCell { VCell(text: " ", attr: Attr(bg: attr.bg), width: 1) }
    private func blankLine() -> [VCell] { Array(repeating: blank(), count: cols) }

    /// 1文字を画面に置く。位置ずれ対策の中心。
    private func put(_ scalar: Unicode.Scalar) {
        var s = scalar
        if lineDrawing, let m = Screen.decGraphics[s.value] { s = m }
        let w = CharWidth.of(s, ambiguousIsWide: ambiguousIsWide)

        if w == 0 {
            // 結合文字：直前に置いた文字のマスにくっつける（か + ゛ → が）
            var col = wrapPending ? cx : cx - 1
            if col >= 0 && lines[cy][col].width == 0 && col > 0 { col -= 1 }
            if col >= 0 { lines[cy][col].text.unicodeScalars.append(s) }
            return
        }

        if wrapPending {
            if autowrap { lines[cy][cols - 1].wrapsToNext = true; cx = 0; lineFeed() }
            wrapPending = false
        }
        if w == 2 && cx == cols - 1 {
            // 全角文字が行末の 1 マスに入らない → そのマスは空けて次の行へ
            guard autowrap else { return }
            lines[cy][cx] = blank()
            lines[cy][cx].text = ""            // 空白ではなく「詰め物」。コピーしても空白にならない
            lines[cy][cx].wrapsToNext = true
            cx = 0
            lineFeed()
        }

        breakWideChar(at: cx)
        if w == 2 { breakWideChar(at: cx + 1) }
        lines[cy][cx] = VCell(text: String(Character(s)), attr: attr, width: UInt8(w))
        if w == 2 { lines[cy][cx + 1] = VCell(text: "", attr: attr, width: 0) }
        lastPrinted = s

        cx += w
        if cx >= cols { cx = cols - 1; wrapPending = true }
    }

    /// 全角文字の片側だけを上書きする場合、残った片割れを空白にする
    private func breakWideChar(at c: Int) {
        guard c < cols else { return }
        if lines[cy][c].width == 0 && c > 0 { lines[cy][c - 1] = blank() }
        if lines[cy][c].width == 2 && c + 1 < cols { lines[cy][c + 1] = blank() }
    }

    // MARK: - 制御文字

    private func control(_ b: UInt8) {
        switch b {
        case 0x07: onBell?()
        case 0x08: if cx > 0 { cx -= 1 }; wrapPending = false
        case 0x09: cx = min(cols - 1, (cx / 8 + 1) * 8); wrapPending = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x0D: cx = 0; wrapPending = false
        case 0x1B: csiBuf.removeAll(keepingCapacity: true); state = .esc
        default: break
        }
    }

    private func lineFeed() {
        wrapPending = false
        if cy == scrollBottom { scrollUp(1) }
        else if cy < rows - 1 { cy += 1 }
    }

    private func reverseIndex() {
        wrapPending = false
        if cy == scrollTop { scrollDown(1) }
        else if cy > 0 { cy -= 1 }
    }

    private func scrollUp(_ n: Int) {
        for _ in 0..<min(n, rows) {
            let line = lines.remove(at: scrollTop)
            if scrollTop == 0 && !isAltScreen { pushToScrollback([line]) }
            lines.insert(blankLine(), at: scrollBottom)
        }
    }

    private func pushToScrollback(_ newLines: [[VCell]]) {
        scrollback.append(contentsOf: newLines)
        scanLog()
        if scrollback.count > maxScrollback + 500 { trimScrollback(scrollback.count - maxScrollback) }
    }

    /// 過去ログの先頭を捨てる。捨てる前に必ずログに書き出しておく
    private func trimScrollback(_ n: Int) {
        scanLog()
        logTrimmed += scrollback[0..<n].filter { $0.last?.wrapsToNext != true }.count
        logScanPhys -= n
        scrollback.removeFirst(n)
        scrollbackTrimmed += n
    }

    // MARK: - ログ

    /// 過去ログのうち、まだ調べていない行を調べ、終わった論理的な行のうち未出力のものを書き出す
    private func scanLog() {
        while logScanPhys < scrollback.count {
            let line = scrollback[logScanPhys]
            let wraps = line.last?.wrapsToNext == true
            if logScanLogical >= logWritten { logPartial += Self.text(of: line, trimTrailing: !wraps) }
            logScanPhys += 1
            if !wraps { endLogLine() }
        }
    }

    private func endLogLine() {
        if logScanLogical >= logWritten {
            onLogLine?(logPartial)
            logWritten = logScanLogical + 1
        }
        logScanLogical += 1
        logPartial = ""
    }

    /// 過去ログの中身が並べ直された（リフローなど）ので、先頭から数え直す
    private func rescanLog() {
        logScanPhys = 0
        logScanLogical = logTrimmed
        logPartial = ""
        scanLog()
    }

    /// 画面に残っている分も含めて、まだ書き出していない行をすべて書き出す（ウインドウを閉じるとき）
    func flushLog() {
        scanLog()
        let screen = savedPrimary ?? lines
        guard let last = screen.lastIndex(where: { l in l.contains { !Self.isBlank($0) } }) else { return }
        let keep = (phys: logScanPhys, logical: logScanLogical, partial: logPartial)
        for line in screen[0...last] {
            let wraps = line.last?.wrapsToNext == true
            if logScanLogical >= logWritten { logPartial += Self.text(of: line, trimTrailing: !wraps) }
            if !wraps { endLogLine() }
        }
        if !logPartial.isEmpty { endLogLine() }
        // 画面の行はまだ過去ログに入っていないので、調べた位置は元に戻す（書き出し済みの数だけ進める）
        (logScanPhys, logScanLogical, logPartial) = keep
    }

    private static func text(of line: [VCell], trimTrailing: Bool) -> String {
        var s = line.map(\.text).joined()
        if trimTrailing { while s.last == " " { s.removeLast() } }
        return s
    }

    private func scrollDown(_ n: Int) {
        for _ in 0..<min(n, rows) {
            lines.remove(at: scrollBottom)
            lines.insert(blankLine(), at: scrollTop)
        }
    }

    private func erase(row: Int, from: Int, to: Int) {
        let from = max(0, from), to = min(cols - 1, to)
        guard from <= to else { return }
        if from > 0 && lines[row][from].width == 0 { lines[row][from - 1] = blank() }
        if to + 1 < cols && lines[row][to + 1].width == 0 { lines[row][to + 1] = blank() }
        for c in from...to { lines[row][c] = blank() }
    }

    // MARK: - サイズ変更

    /// 画面のマス数を変える。
    /// 通常画面と過去ログをまとめて新しい幅で折り返し直す（リフロー）。高さを増やすと過去ログの行が画面に戻る。
    /// 全画面アプリ用の代替画面は折り返し直さない（vim などは自分で描き直すため）。
    func resize(cols newCols: Int, rows newRows: Int) {
        guard newCols > 0, newRows > 0, newCols != cols || newRows != rows else { return }

        if isAltScreen {
            // 代替画面は切る／埋めるだけ。裏の通常画面は折り返し直しておく
            lines = lines.map { fitWidth($0, newCols) }
            fitHeight(&lines, cursorRow: &cy, newCols: newCols, newRows: newRows, toScrollback: false)
            if let p = savedPrimary {
                let r = reflow(p, cursorX: saved.x, cursorY: saved.y, pending: false, newCols: newCols, newRows: newRows)
                savedPrimary = r.screen
                saved.x = r.cx
                saved.y = r.cy
            }
        } else {
            let r = reflow(lines, cursorX: cx, cursorY: cy, pending: wrapPending, newCols: newCols, newRows: newRows)
            lines = r.screen
            cx = r.cx
            cy = r.cy
            wrapPending = r.pending
        }

        rescanLog()
        if scrollback.count > maxScrollback + 500 { trimScrollback(scrollback.count - maxScrollback) }
        let pending = wrapPending
        cols = newCols
        rows = newRows
        cx = min(cx, cols - 1)
        cy = min(cy, rows - 1)
        saved.x = min(saved.x, cols - 1)
        saved.y = min(saved.y, rows - 1)
        scrollTop = 0
        scrollBottom = rows - 1
        wrapPending = pending
    }

    private func fitWidth(_ line: [VCell], _ newCols: Int) -> [VCell] {
        var l = line
        if l.count > newCols {
            l.removeLast(l.count - newCols)
            if l[newCols - 1].width == 2 { l[newCols - 1] = VCell(text: " ", attr: l[newCols - 1].attr, width: 1) }
        } else if l.count < newCols {
            l.append(contentsOf: Array(repeating: VCell(), count: newCols - l.count))
        }
        for i in l.indices where l[i].wrapsToNext { l[i].wrapsToNext = false }
        return l
    }

    private func fitHeight(_ buf: inout [[VCell]], cursorRow: inout Int, newCols: Int, newRows: Int, toScrollback: Bool) {
        if buf.count > newRows {
            // カーソルより下の空き行から先に削り、それでも足りなければ上の行を過去ログへ
            let excess = buf.count - newRows
            let fromTop = min(excess, max(0, cursorRow - (newRows - 1)))
            if fromTop > 0 {
                if toScrollback { scrollback.append(contentsOf: buf[0..<fromTop]) }
                buf.removeFirst(fromTop)
                cursorRow -= fromTop
            }
            buf.removeLast(buf.count - newRows)
        } else {
            while buf.count < newRows { buf.append(Array(repeating: VCell(), count: newCols)) }
        }
    }

    private static func isBlank(_ c: VCell) -> Bool { c.width == 1 && c.text == " " && c.attr == Attr() }

    /// 過去ログ＋画面を「論理的な行」（自動折り返しでつながった行のまとまり）に戻し、新しい幅で並べ直す。
    /// カーソルは、論理的な行の中で何マス目にいたかを保ったまま新しい位置へ移す。
    private func reflow(_ screenLines: [[VCell]], cursorX: Int, cursorY: Int, pending: Bool,
                        newCols: Int, newRows: Int) -> (screen: [[VCell]], cx: Int, cy: Int, pending: Bool) {
        let all = scrollback + screenLines
        let cursorPhys = scrollback.count + cursorY
        var out: [[VCell]] = []
        var row: [VCell] = []
        var newCursor: (row: Int, col: Int)?
        var newPending = false
        var lastContentRow = -1

        func endRow(wrapped: Bool) {
            while row.count < newCols { row.append(VCell()) }
            if wrapped { row[newCols - 1].wrapsToNext = true }
            out.append(row)
            row = []
        }

        var i = 0
        while i < all.count {
            // 1) 論理的な行を集める
            var cells: [VCell] = []
            var cursorOffset: Int?
            var j = i
            while j < all.count {
                var part = all[j]
                let wraps = part.last?.wrapsToNext == true && j + 1 < all.count
                if wraps, let last = part.last, last.text.isEmpty, last.width == 1 { part.removeLast() }  // 全角の詰め物
                if j == cursorPhys { cursorOffset = cells.count + min(cursorX, max(0, part.count - 1)) + (pending ? 1 : 0) }
                for k in part.indices where part[k].wrapsToNext { part[k].wrapsToNext = false }
                cells += part
                j += 1
                if !wraps { break }
            }

            // 2) 行末の空白を落とす（カーソルより手前は残す）
            var end = cells.count
            while end > 0 && Self.isBlank(cells[end - 1]) { end -= 1 }
            if let co = cursorOffset { end = max(end, min(co, cells.count)) }
            if end < cells.count && cells[end].width == 0 { end += 1 }
            cells.removeLast(cells.count - end)

            // 3) 新しい幅で並べる
            var col = 0
            var k = 0
            while k < cells.count {
                let c = cells[k]
                if c.width == 0 { k += 1; continue }
                let w = Int(c.width)
                if col + w > newCols {
                    if w == 2 && col == newCols - 1 { row.append(VCell(text: "", attr: Attr(), width: 1)) }
                    endRow(wrapped: true)
                    col = 0
                }
                if let co = cursorOffset, newCursor == nil, co >= k, co < k + w {
                    newCursor = (out.count, col)
                }
                row.append(c)
                k += 1
                if w == 2 {
                    if k < cells.count && cells[k].width == 0 { row.append(cells[k]); k += 1 }
                    else { row.append(VCell(text: "", attr: c.attr, width: 0)) }
                }
                col += w
            }
            if cursorOffset != nil && newCursor == nil {
                // カーソルが内容の末尾にあった
                if col >= newCols { newCursor = (out.count, newCols - 1); newPending = true }
                else { newCursor = (out.count, col) }
            }
            endRow(wrapped: false)
            if !cells.isEmpty || cursorOffset != nil { lastContentRow = out.count - 1 }
            i = j
        }

        // 4) カーソルが見える範囲で、なるべく下詰めに画面を切り出す。それより上は過去ログへ
        let cursorRow = newCursor?.row ?? max(0, out.count - 1)
        let bottom = max(cursorRow, lastContentRow)
        let top = min(cursorRow, max(0, bottom + 1 - newRows))
        var screen = Array(out[top..<min(out.count, top + newRows)])
        while screen.count < newRows { screen.append(Array(repeating: VCell(), count: newCols)) }
        scrollback = Array(out[0..<top])
        return (screen, newCursor?.col ?? 0, cursorRow - top, newPending)
    }

    // MARK: - ESC シーケンス

    private func escDispatch(_ b: UInt8) {
        state = .ground
        switch b {
        case A("["): csiBuf.removeAll(keepingCapacity: true); state = .csi
        case A("]"): oscBuf.removeAll(keepingCapacity: true); state = .osc
        case A("P"): state = .dcs
        case A("("), A(")"), A("*"), A("+"), A("#"): escArgFor = b; state = .escArg
        case A("7"): saved = (cx, cy, attr)
        case A("8"): cx = saved.x; cy = saved.y; attr = saved.attr; wrapPending = false
        case A("D"): lineFeed()
        case A("E"): cx = 0; lineFeed()
        case A("M"): reverseIndex()
        case A("c"): reset()
        default: break  // ESC = / ESC > など、今は無視
        }
    }

    private func reset() {
        lines = Array(repeating: Array(repeating: VCell(), count: cols), count: rows)
        savedPrimary = nil
        cx = 0; cy = 0; attr = Attr(); wrapPending = false
        scrollTop = 0; scrollBottom = rows - 1
        appCursorKeys = false; cursorVisible = true; bracketedPaste = false; autowrap = true
        lineDrawing = false
    }

    // MARK: - CSI シーケンス（ESC [ ...）

    private func csiDispatch(_ final: UInt8) {
        var buf = csiBuf
        var priv: UInt8 = 0
        if let f = buf.first, (0x3C...0x3F).contains(f) { priv = f; buf.removeFirst() }
        var hasIntermediate = false
        while let l = buf.last, (0x20...0x2F).contains(l) { hasIntermediate = true; buf.removeLast() }
        if hasIntermediate { return }  // カーソル形状の指定など、今は無視

        let ps: [Int] = String(decoding: buf, as: UTF8.self)
            .replacingOccurrences(of: ":", with: ";")
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { Int($0) ?? 0 }
        func p(_ i: Int, _ d: Int) -> Int { i < ps.count && ps[i] != 0 ? ps[i] : d }
        let n = p(0, 1)

        if priv == A("?") {
            if final == A("h") || final == A("l") { setPrivateModes(ps, on: final == A("h")) }
            return
        }
        if priv == A(">") && final == A("c") { onResponse?(Array("\u{1B}[>0;0;0c".utf8)); return }
        if priv != 0 { return }

        if final != A("m") { wrapPending = false }

        switch final {
        case A("@"): // 文字の挿入
            let k = min(n, cols - cx)
            lines[cy].insert(contentsOf: Array(repeating: blank(), count: k), at: cx)
            lines[cy].removeLast(k)
            if lines[cy][cols - 1].width == 2 { lines[cy][cols - 1] = blank() }
        case A("A"): cy = max(cy >= scrollTop ? scrollTop : 0, cy - n)
        case A("B"), A("e"): cy = min(cy <= scrollBottom ? scrollBottom : rows - 1, cy + n)
        case A("C"), A("a"): cx = min(cols - 1, cx + n)
        case A("D"): cx = max(0, cx - n)
        case A("E"): cx = 0; cy = min(rows - 1, cy + n)
        case A("F"): cx = 0; cy = max(0, cy - n)
        case A("G"), A("`"): cx = min(cols - 1, n - 1)
        case A("H"), A("f"): cy = min(rows - 1, p(0, 1) - 1); cx = min(cols - 1, p(1, 1) - 1)
        case A("d"): cy = min(rows - 1, n - 1)
        case A("I"): for _ in 0..<n { cx = min(cols - 1, (cx / 8 + 1) * 8) }
        case A("J"): // 画面の消去
            switch ps.first ?? 0 {
            case 0:
                erase(row: cy, from: cx, to: cols - 1)
                for r in (cy + 1)..<rows { lines[r] = blankLine() }
            case 1:
                for r in 0..<cy { lines[r] = blankLine() }
                erase(row: cy, from: 0, to: cx)
            case 2:
                // 通常画面では、消す内容を過去ログへ送る（Ctrl+L や clear の前の内容もログに残る）
                if !isAltScreen, let last = lines.lastIndex(where: { l in l.contains { !Self.isBlank($0) } }) {
                    pushToScrollback(Array(lines[0...last]))
                }
                for r in 0..<rows { lines[r] = blankLine() }
            case 3:
                for r in 0..<rows { lines[r] = blankLine() }
                scanLog()
                logTrimmed = logScanLogical
                logScanPhys = 0
                logPartial = ""
                scrollbackTrimmed += scrollback.count
                scrollback.removeAll()
            default: break
            }
        case A("K"): // 行の消去
            switch ps.first ?? 0 {
            case 0: erase(row: cy, from: cx, to: cols - 1)
            case 1: erase(row: cy, from: 0, to: cx)
            case 2: erase(row: cy, from: 0, to: cols - 1)
            default: break
            }
        case A("L"): // 行の挿入
            if (scrollTop...scrollBottom).contains(cy) {
                for _ in 0..<min(n, scrollBottom - cy + 1) {
                    lines.remove(at: scrollBottom)
                    lines.insert(blankLine(), at: cy)
                }
                cx = 0
            }
        case A("M"): // 行の削除
            if (scrollTop...scrollBottom).contains(cy) {
                for _ in 0..<min(n, scrollBottom - cy + 1) {
                    lines.remove(at: cy)
                    lines.insert(blankLine(), at: scrollBottom)
                }
                cx = 0
            }
        case A("P"): // 文字の削除
            let k = min(n, cols - cx)
            if lines[cy][cx].width == 0 && cx > 0 { lines[cy][cx - 1] = blank() }
            lines[cy].removeSubrange(cx..<(cx + k))
            lines[cy].append(contentsOf: Array(repeating: blank(), count: k))
            if lines[cy][cx].width == 0 { lines[cy][cx] = blank() }
        case A("X"): erase(row: cy, from: cx, to: cx + n - 1)
        case A("S"): scrollUp(n)
        case A("T"): scrollDown(n)
        case A("b"): if let s = lastPrinted { for _ in 0..<min(n, 1000) { put(s) } }
        case A("m"): sgr(ps)
        case A("r"):
            let top = p(0, 1) - 1, bottom = min(rows, p(1, rows)) - 1
            if top < bottom { scrollTop = top; scrollBottom = bottom; cx = 0; cy = 0 }
        case A("s"): saved = (cx, cy, attr)
        case A("u"): cx = saved.x; cy = saved.y; attr = saved.attr
        case A("n"):
            if ps.first == 6 { onResponse?(Array("\u{1B}[\(cy + 1);\(cx + 1)R".utf8)) }
            else if ps.first == 5 { onResponse?(Array("\u{1B}[0n".utf8)) }
        case A("c"): onResponse?(Array("\u{1B}[?1;2c".utf8))
        default: break
        }
    }

    private func setPrivateModes(_ ps: [Int], on: Bool) {
        for m in ps {
            switch m {
            case 1: appCursorKeys = on
            case 7: autowrap = on
            case 25: cursorVisible = on
            case 47, 1047: on ? enterAlt() : exitAlt()
            case 1049:
                if on { saved = (cx, cy, attr); enterAlt() }
                else { exitAlt(); cx = saved.x; cy = saved.y; attr = saved.attr }
            case 2004: bracketedPaste = on
            default: break  // マウス報告などは今は無視
            }
        }
    }

    private func enterAlt() {
        guard savedPrimary == nil else { return }
        savedPrimary = lines
        lines = Array(repeating: blankLine(), count: rows)
    }

    private func exitAlt() {
        guard let p = savedPrimary else { return }
        lines = p
        savedPrimary = nil
    }

    /// 文字の色・装飾（ESC [ ... m）
    private func sgr(_ ps: [Int]) {
        var i = 0
        while i < ps.count {
            let c = ps[i]
            switch c {
            case 0: attr = Attr()
            case 1: attr.bold = true
            case 2: attr.dim = true
            case 4: attr.underline = true
            case 7: attr.inverse = true
            case 22: attr.bold = false; attr.dim = false
            case 24: attr.underline = false
            case 27: attr.inverse = false
            case 30...37: attr.fg = .index(UInt8(c - 30))
            case 39: attr.fg = .default
            case 40...47: attr.bg = .index(UInt8(c - 40))
            case 49: attr.bg = .default
            case 90...97: attr.fg = .index(UInt8(c - 90 + 8))
            case 100...107: attr.bg = .index(UInt8(c - 100 + 8))
            case 38, 48:
                var color: TermColor?
                if i + 2 < ps.count && ps[i + 1] == 5 {
                    color = .index(UInt8(clamping: ps[i + 2])); i += 2
                } else if i + 4 < ps.count && ps[i + 1] == 2 {
                    color = .rgb(UInt8(clamping: ps[i + 2]), UInt8(clamping: ps[i + 3]), UInt8(clamping: ps[i + 4])); i += 4
                }
                if let color { if c == 38 { attr.fg = color } else { attr.bg = color } }
            default: break
            }
            i += 1
        }
    }

    // MARK: - OSC（ESC ] ...）ウィンドウタイトルなど

    private func oscDispatch() {
        let s = String(decoding: oscBuf, as: UTF8.self)
        if s.hasPrefix("0;") || s.hasPrefix("2;") { title = String(s.dropFirst(2)) }
    }

    /// ESC ( 0 のときに使う罫線文字の対応表
    private static let decGraphics: [UInt32: Unicode.Scalar] = [
        0x60: "◆", 0x61: "▒", 0x66: "°", 0x67: "±", 0x6A: "┘", 0x6B: "┐", 0x6C: "┌", 0x6D: "└",
        0x6E: "┼", 0x6F: "⎺", 0x70: "⎻", 0x71: "─", 0x72: "⎼", 0x73: "⎽", 0x74: "├", 0x75: "┤",
        0x76: "┴", 0x77: "┬", 0x78: "│", 0x79: "≤", 0x7A: "≥", 0x7B: "π", 0x7C: "≠", 0x7D: "£", 0x7E: "·",
    ]
}
