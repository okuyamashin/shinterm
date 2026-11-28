// 中身（TermCore）と表示側の約束ごと。
// 表示側はこのファイルの型だけを知っていればよい。

/// 確定済みの色
public struct RGB: Equatable, Hashable, Sendable {
    public var r, g, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }
}

/// 1マス分の表示内容
public struct Cell: Equatable, Sendable {
    /// このマスに描く文字。濁点などの結合文字はまとめ済み。width == 0 のときは空文字。
    public var text: String
    /// 1 = 半角, 2 = 全角の左半分（右隣のマスまで使って描く）, 0 = 全角の右半分（何も描かない）
    public var width: Int
    public var fg: RGB
    public var bg: RGB
    public var bold: Bool
    public var underline: Bool
    /// 範囲選択されているか（色は選択色に置き換え済み。表示側はそのまま描けばよい）
    public var selected: Bool
}

/// カーソル位置（マス単位、左上が 0,0）
public struct Cursor: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}

/// ある時点の画面全体。cols × rows 個のマスを必ずすべて埋めて渡す。
public struct Frame: Sendable {
    public let cols: Int
    public let rows: Int
    /// 行優先。cells[y * cols + x]
    public let cells: [Cell]
    /// 非表示のとき・過去ログを見ているときは nil
    public let cursor: Cursor?
    public let title: String
    /// テーマの色（何も指定されていない部分・カーソル・日本語入力中の文字に使う）
    public let defaultForeground: RGB
    public let defaultBackground: RGB
    public let cursorColor: RGB

    public func cell(x: Int, y: Int) -> Cell { cells[y * cols + x] }
}

/// 特殊キー
public enum Key: Equatable, Sendable {
    case up, down, left, right
    case home, end, pageUp, pageDown, insert, forwardDelete
    case enter, tab, backspace, escape
    case function(Int)      // F1〜F12
    case char(Character)    // Ctrl / Alt と組み合わせた通常キー（例: Ctrl+C）
}

public struct Modifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let alt   = Modifiers(rawValue: 2)
    public static let ctrl  = Modifiers(rawValue: 4)
}

/// 表示側から中身への入力
public enum Input: Sendable {
    /// 文字列（日本語入力で確定した文字もここ）
    case text(String)
    case key(Key, Modifiers)
    case paste(String)
    /// 過去ログのスクロール。正で上（古い方）へ。
    case scroll(lines: Int)
    /// 画面のマス数を変える（ウィンドウのサイズ変更など）。シェルにも新しいサイズが伝わる。
    case resize(cols: Int, rows: Int)

    // 範囲選択。x, y は「今見えている画面」のマス座標。
    // 選択範囲は中身が覚えるので、スクロールしても選択した文字に付いていく。
    /// マウスを押した位置（ここが起点。まだ何も選択されていない状態にする）
    case selectStart(x: Int, y: Int)
    /// ドラッグ中の位置（起点からここまでを選択）
    case selectExtend(x: Int, y: Int)
    /// ダブルクリック：単語を選択
    case selectWord(x: Int, y: Int)
    /// トリプルクリック：行を選択
    case selectLine(y: Int)
    case selectClear
}
