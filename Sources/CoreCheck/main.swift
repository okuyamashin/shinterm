// 中身（TermCore）だけの動作確認。シェルは起動せず、バイト列を直接流し込んで Frame を調べる。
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

print(failures == 0 ? "\nすべて OK" : "\n\(failures) 件 NG")
