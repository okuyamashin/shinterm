// 中身（TermCore）だけの動作確認。シェルは起動せず、バイト列を直接流し込んで Frame を調べる。
import Foundation
import TermCore

var failures = 0
func check(_ name: String, _ input: String, cols: Int = 80, _ test: (Frame) -> Bool) {
    let core = TerminalCore(cols: cols, rows: 5)
    core.feed(Array(input.utf8))
    let ok = test(core.frame())
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", name)
}
func widths(_ f: Frame, row: Int, _ n: Int) -> [Int] { (0..<n).map { f.cell(x: $0, y: row).width } }

check("全角は 2 マス", "あいう") { f in
    widths(f, row: 0, 7) == [2, 0, 2, 0, 2, 0, 1] && f.cursor == Cursor(x: 6, y: 0)
}
check("濁点の結合（macOS のファイル名形式）", "か\u{3099}き") { f in
    f.cell(x: 0, y: 0).text == "か\u{3099}" && f.cell(x: 2, y: 0).text == "き" && f.cursor?.x == 4
}
check("曖昧幅は 1 マス", "○■※→") { f in widths(f, row: 0, 4) == [1, 1, 1, 1] }
check("絵文字は 2 マス", "😀a") { f in widths(f, row: 0, 3) == [2, 0, 1] }
check("行末に全角が入らなければ次の行へ", String(repeating: "x", count: 79) + "あ") { f in
    f.cell(x: 79, y: 0).text == "" && f.cell(x: 0, y: 1).text == "あ" && f.cursor == Cursor(x: 2, y: 1)
}
check("全角の左半分を半角で上書き", "あ\ra") { f in
    f.cell(x: 0, y: 0).text == "a" && f.cell(x: 1, y: 0).text == " " && f.cell(x: 1, y: 0).width == 1
}
check("全角の右半分を上書き", "あ\u{1B}[2Gb") { f in
    f.cell(x: 0, y: 0).text == " " && f.cell(x: 1, y: 0).text == "b"
}
check("色（31 = 赤）", "\u{1B}[31mR\u{1B}[0mN") { f in
    f.cell(x: 0, y: 0).fg != f.cell(x: 1, y: 0).fg
}
check("カーソル位置指定と行消去", "abc\u{1B}[1;2H\u{1B}[K") { f in
    f.cell(x: 0, y: 0).text == "a" && f.cell(x: 1, y: 0).text == " " && f.cursor == Cursor(x: 1, y: 0)
}
check("UTF-8 が読み込みの途中で切れても大丈夫", "") { _ in
    let core = TerminalCore(cols: 10, rows: 2)
    let bytes = Array("漢字".utf8)
    core.feed(bytes[0..<2]); core.feed(bytes[2..<4]); core.feed(bytes[4...])
    let f = core.frame()
    return f.cell(x: 0, y: 0).text == "漢" && f.cell(x: 2, y: 0).text == "字"
}

// ---- テーマ ----
do {
    let core = TerminalCore(cols: 10, rows: 2)
    core.feed(Array("\u{1B}[31mA\u{1B}[38;2;1;2;3mB\u{1B}[0mC".utf8))
    core.theme = .light
    let f = core.frame()
    let ok = f.defaultBackground == Theme.light.background
        && f.cell(x: 0, y: 0).fg == Theme.light.ansi[1]      // 1 番の色はテーマに従う
        && f.cell(x: 1, y: 0).fg == RGB(1, 2, 3)              // RGB 直接指定は変わらない
        && f.cell(x: 2, y: 0).fg == Theme.light.foreground    // 指定なしはテーマの文字色
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", "テーマを変えると番号の色と標準色だけが変わる")
}

// ---- 範囲選択とコピー ----
func selCheck(_ name: String, _ input: String, cols: Int = 80, _ ops: [Input], _ expected: String?) {
    let core = TerminalCore(cols: cols, rows: 5)
    core.feed(Array(input.utf8))
    for op in ops { core.send(op) }
    let got = core.selectedText()
    let ok = got == expected
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", name, ok ? "" : "→ \(String(describing: got))")
}
selCheck("ドラッグで選択", "hello world", [.selectStart(x: 0, y: 0), .selectExtend(x: 4, y: 0)], "hello")
selCheck("クリックだけでは選択されない", "hello", [.selectStart(x: 1, y: 0)], nil)
selCheck("全角の右半分から始めても文字ごと取れる", "あいうえお", [.selectStart(x: 3, y: 0), .selectExtend(x: 4, y: 0)], "いう")
selCheck("逆向きドラッグ", "abc\r\ndef", [.selectStart(x: 1, y: 1), .selectExtend(x: 1, y: 0)], "bc\nde")
selCheck("行末の空白は取り除く", "ab\r\ncd", [.selectStart(x: 0, y: 0), .selectExtend(x: 10, y: 1)], "ab\ncd")
selCheck("自動折り返しはつなげてコピー", "abcdefgh", cols: 5, [.selectStart(x: 0, y: 0), .selectExtend(x: 2, y: 1)], "abcdefgh")
selCheck("ダブルクリックで単語", "ls -la /tmp", [.selectWord(x: 8, y: 0)], "/tmp")
selCheck("ダブルクリックで日本語の語", "echo 日本語テスト ok", [.selectWord(x: 6, y: 0)], "日本語テスト")
selCheck("トリプルクリックで行", "  indented line", [.selectLine(y: 0)], "  indented line")
selCheck("濁点の結合文字もそのまま", "か\u{3099}き", [.selectStart(x: 0, y: 0), .selectExtend(x: 3, y: 0)], "か\u{3099}き")
selCheck("折り返しをまたぐ単語（後半をダブルクリック）", "ab hello", cols: 5, [.selectWord(x: 0, y: 1)], "hello")
selCheck("折り返しをまたぐ単語（前半をダブルクリック）", "ab hello", cols: 5, [.selectWord(x: 3, y: 0)], "hello")
selCheck("全角が行末に入らず折り返した語", "abあいう", cols: 5, [.selectWord(x: 0, y: 1)], "あいう")
selCheck("全角の折り返しでコピーに空白が混ざらない", "abあいう", cols: 5, [.selectStart(x: 0, y: 0), .selectExtend(x: 3, y: 1)], "abあいう")
selCheck("本物の改行はまたがない", "ab hel\r\nlo", cols: 10, [.selectWord(x: 0, y: 1)], "lo")

// ---- サイズ変更 ----
func resizeCheck(_ name: String, cols: Int = 10, rows: Int = 5, _ input: String, _ ops: [Input], _ test: (Frame) -> Bool) {
    let core = TerminalCore(cols: cols, rows: rows)
    core.feed(Array(input.utf8))
    for op in ops { core.send(op) }
    let ok = test(core.frame())
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", name)
}
func rowText(_ f: Frame, _ y: Int) -> String {
    var s = ""
    for x in 0..<f.cols { s += f.cell(x: x, y: y).text }
    while s.hasSuffix(" ") { s.removeLast() }
    return s
}
resizeCheck("幅を狭めると折り返し直し、カーソルは末尾へ", "abcdef", [.resize(cols: 4, rows: 5)]) { f in
    f.cols == 4 && rowText(f, 0) == "abcd" && rowText(f, 1) == "ef" && f.cursor == Cursor(x: 2, y: 1)
}
resizeCheck("全角が行末に入らなければ次の行へ回す", "abcあ", [.resize(cols: 4, rows: 5)]) { f in
    rowText(f, 0) == "abc" && f.cell(x: 0, y: 1).text == "あ" && f.cursor == Cursor(x: 2, y: 1)
}
resizeCheck("幅を広げると空白で埋まる", "abc", [.resize(cols: 20, rows: 5)]) { f in
    f.cols == 20 && f.cells.count == 20 * 5 && rowText(f, 0) == "abc"
}
resizeCheck("高さを縮めるとカーソル行が残り、上は過去ログへ", "1\r\n2\r\n3\r\n4\r\n5", [.resize(cols: 10, rows: 3)]) { f in
    f.rows == 3 && rowText(f, 0) == "3" && rowText(f, 2) == "5" && f.cursor == Cursor(x: 1, y: 2)
}
resizeCheck("過去ログに送った行はスクロールで見える", "1\r\n2\r\n3\r\n4\r\n5", [.resize(cols: 10, rows: 3), .scroll(lines: 2)]) { f in
    rowText(f, 0) == "1" && rowText(f, 1) == "2"
}
resizeCheck("カーソルが上にあるときは下の空き行を削る", "top", [.resize(cols: 10, rows: 2)]) { f in
    rowText(f, 0) == "top" && f.cursor == Cursor(x: 3, y: 0)
}
// ---- リフロー ----
resizeCheck("広げると折り返していた行が 1 行に戻る", "0123456789ABCDE\r\nX", [.resize(cols: 20, rows: 5)]) { f in
    rowText(f, 0) == "0123456789ABCDE" && rowText(f, 1) == "X" && f.cursor == Cursor(x: 1, y: 1)
}
resizeCheck("狭めて戻すと元どおり", "0123456789ABCDE\r\nX", [.resize(cols: 4, rows: 5), .resize(cols: 10, rows: 5)]) { f in
    rowText(f, 0) == "0123456789" && rowText(f, 1) == "ABCDE" && rowText(f, 2) == "X" && f.cursor == Cursor(x: 1, y: 2)
}
resizeCheck("本物の改行はつながない", "ab\r\ncd", [.resize(cols: 20, rows: 5)]) { f in
    rowText(f, 0) == "ab" && rowText(f, 1) == "cd"
}
resizeCheck("日本語を狭めて戻す", "あいうえお\r\nok", [.resize(cols: 5, rows: 5), .resize(cols: 10, rows: 5)]) { f in
    rowText(f, 0) == "あいうえお" && rowText(f, 1) == "ok" && f.cursor == Cursor(x: 2, y: 1)
}
resizeCheck("日本語を狭めると全角単位で折り返す", "あいうえお\r\nok", [.resize(cols: 5, rows: 5)]) { f in
    rowText(f, 0) == "あい" && rowText(f, 1) == "うえ" && rowText(f, 2) == "お" && rowText(f, 3) == "ok"
}
resizeCheck("行の途中のカーソルも同じ文字の上に残る", "abcdefghijkl\u{1B}[2D", [.resize(cols: 20, rows: 5)]) { f in
    rowText(f, 0) == "abcdefghijkl" && f.cursor == Cursor(x: 10, y: 0)
}
resizeCheck("高さを増やすと過去ログの行が画面に戻る", rows: 3, "1\r\n2\r\n3\r\n4\r\n5", [.resize(cols: 10, rows: 5)]) { f in
    rowText(f, 0) == "1" && rowText(f, 4) == "5" && f.cursor == Cursor(x: 1, y: 4)
}
resizeCheck("狭めて押し出された行は過去ログに入る", rows: 3, "0123456789\r\nX", [.resize(cols: 5, rows: 3), .scroll(lines: 1)]) { f in
    rowText(f, 0) == "01234" && rowText(f, 1) == "56789"
}

do {
    let core = TerminalCore(cols: 10, rows: 5)
    core.send(.resize(cols: 4, rows: 5))
    core.feed(Array("abcdef".utf8))
    let f = core.frame()
    let ok = rowText(f, 0) == "abcd" && rowText(f, 1) == "ef"
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", "変更後は新しい幅で折り返す")
}

// ---- ログ（画面から流れた行の書き出し） ----
/// ops は文字列（流し込む）か Input（送る）。flush すると画面に残った分も書き出す
enum LogOp { case feed(String), send(Input), flush }
func logCheck(_ name: String, cols: Int = 10, rows: Int = 3, _ ops: [LogOp], _ expected: [String]) {
    let core = TerminalCore(cols: cols, rows: rows)
    var log: [String] = []
    core.onLogLine = { log.append($0) }
    for op in ops {
        switch op {
        case .feed(let t): core.feed(Array(t.utf8))
        case .send(let i): core.send(i)
        case .flush: core.flushLog()
        }
    }
    let ok = log == expected
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", name + (ok ? "" : "  → \(log)"))
}
logCheck("流れた行だけ書き出す", [.feed("1\r\n2\r\n3\r\n4\r\n5")], ["1", "2"])
logCheck("閉じるときに画面の残りも書き出す", [.feed("1\r\n2\r\n3\r\n4\r\n5"), .flush], ["1", "2", "3", "4", "5"])
logCheck("2 回書き出しても重ならない", [.feed("1\r\n2\r\n3\r\n4"), .flush, .flush], ["1", "2", "3", "4"])
logCheck("自動で折り返した行はつなげる", cols: 4, rows: 2, [.feed("abcdefg\r\nx\r\ny")], ["abcdefg"])
logCheck("日本語の折り返しもつなげる", cols: 5, rows: 2, [.feed("あいう\r\nx\r\ny")], ["あいう"])
logCheck("行末の空白は落とす", [.feed("a   \r\nb\r\nc\r\nd")], ["a"])
logCheck("高さを増やして戻った行は、もう一度流れても重ならない",
         [.feed("1\r\n2\r\n3\r\n4\r\n5"), .send(.resize(cols: 10, rows: 5)), .feed("\r\n6\r\n7"), .flush],
         ["1", "2", "3", "4", "5", "6", "7"])
logCheck("高さを縮めて押し出された行も書き出す", rows: 5, [.feed("1\r\n2\r\n3"), .send(.resize(cols: 10, rows: 2))], ["1"])
logCheck("幅を変えても重ならない", rows: 2,
         [.feed("0123456789ABC\r\nx\r\ny"), .send(.resize(cols: 4, rows: 2)), .send(.resize(cols: 20, rows: 2)), .flush],
         ["0123456789ABC", "x", "y"])
logCheck("clear する前の内容も残る", [.feed("a\r\nb\u{1B}[H\u{1B}[2J\u{1B}[3Jc"), .flush], ["a", "b", "c"])
logCheck("全画面アプリの画面は書き出さない",
         [.feed("a\r\n\u{1B}[?1049hvim1\r\nvim2\r\nvim3\r\nvim4\u{1B}[?1049l"), .flush], ["a"])
do {
    let core = TerminalCore(cols: 10, rows: 5)
    var log: [String] = []
    core.onLogLine = { log.append($0) }
    core.feed(Array((0..<12000).map { "L\($0)" }.joined(separator: "\r\n").utf8))
    core.flushLog()
    let ok = log == (0..<12000).map { "L\($0)" }
    if !ok { failures += 1 }
    print(ok ? "OK  " : "NG  ", "過去ログの上限を超えても全部書き出す")
}

// ---- 本物のシェルでの確認（--live を付けたときだけ） ----
if CommandLine.arguments.contains("--live") {
    liveShellCheck()
}
func liveShellCheck() {
    let core = TerminalCore(cols: 80, rows: 24)
    do { try core.start() } catch { print("NG   シェルを起動できない"); failures += 1; return }
    func wait(_ sec: Double) { RunLoop.main.run(until: Date().addingTimeInterval(sec)) }
    wait(1.5)
    core.send(.resize(cols: 100, rows: 30))
    wait(0.3)
    core.send(.text("stty size\r"))
    wait(1.0)
    let f = core.frame()
    let text = (0..<f.rows).map { rowText(f, $0) }.joined(separator: "\n")
    let ok = text.contains("30 100")
    if !ok { failures += 1; print(text) }
    print(ok ? "OK  " : "NG  ", "シェルに新しいサイズが届く（stty size → 30 100）")
    core.stop()
}

// ---- 速さの目安（--perf を付けたときだけ） ----
if CommandLine.arguments.contains("--perf") {
    let core = TerminalCore(cols: 80, rows: 24)
    let line = String(repeating: "あいうえおabcde", count: 8) + "\r\n"   // 120 マス → 折り返しあり
    core.feed(Array(String(repeating: line, count: 10_000).utf8))
    let start = Date()
    for i in 0..<10 { core.send(.resize(cols: 80 + i * 4, rows: 24 + i)) }
    let ms = Date().timeIntervalSince(start) * 1000 / 10
    print(String(format: "     過去ログ約 1 万行のリフロー：1 回あたり %.0f ms", ms))
}

print(failures == 0 ? "\nすべて OK" : "\n\(failures) 件 NG")
