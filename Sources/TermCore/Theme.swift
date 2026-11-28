// テーマ：プログラムが「1 番の色」「普通の文字色」などと指定したときに、実際にどの RGB を使うかの表。
// RGB を直接指定された色（ESC[38;2;r;g;bm）や 256 色表の 16〜255 番は、テーマでは変わらない。

public struct Theme: Equatable, Sendable {
    public var name: String
    public var foreground: RGB      // 普通の文字色
    public var background: RGB      // 普通の背景色
    public var cursor: RGB
    public var selection: RGB       // 範囲選択の背景色
    /// 0〜7: 黒 赤 緑 黄 青 マゼンタ シアン 白, 8〜15: その明るい版
    public var ansi: [RGB]

    public init(name: String, foreground: RGB, background: RGB, cursor: RGB, selection: RGB, ansi: [RGB]) {
        precondition(ansi.count == 16)
        self.name = name
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.selection = selection
        self.ansi = ansi
    }
}

private func hex(_ v: UInt32) -> RGB { RGB(UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)) }
private func hexes(_ vs: [UInt32]) -> [RGB] { vs.map(hex) }

extension Theme {
    /// 最初のテーマ（これまでの色）
    public static let standard = Theme(
        name: "デフォルト",
        foreground: hex(0xD4D4D4), background: hex(0x1E1E1E), cursor: hex(0xAEAFAD), selection: hex(0x264F78),
        ansi: hexes([0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
                     0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF]))

    public static let light = Theme(
        name: "ライト",
        foreground: hex(0x2B2B2B), background: hex(0xFAFAF7), cursor: hex(0x4A4A4A), selection: hex(0xB4D5FE),
        ansi: hexes([0x2B2B2B, 0xC0322B, 0x2E7D32, 0x9A6B00, 0x1F5FBF, 0x9C3DA0, 0x0F7C8C, 0xA8A8A8,
                     0x6B6B6B, 0xE0443E, 0x3E9A44, 0xB88400, 0x3A78DB, 0xBD55C0, 0x1597A8, 0x5A5A5A]))

    public static let navy = Theme(
        name: "ネイビー",
        foreground: hex(0xD8DEE9), background: hex(0x14213A), cursor: hex(0xE5C07B), selection: hex(0x2F4B7A),
        ansi: hexes([0x1B2840, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xD8DEE9,
                     0x5C6B86, 0xFF7B86, 0xB5E08F, 0xFFD58A, 0x82C4FF, 0xDE93F0, 0x79D3DE, 0xFFFFFF]))

    public static let retroGreen = Theme(
        name: "グリーン（昔の端末風）",
        foreground: hex(0x33FF66), background: hex(0x081208), cursor: hex(0x33FF66), selection: hex(0x1F5F2F),
        ansi: hexes([0x0C1F0C, 0x5FBF5F, 0x33FF66, 0x9FFF7F, 0x2FAF5F, 0x7FDF7F, 0x5FFFAF, 0xBFFFBF,
                     0x2F5F2F, 0x8FEF8F, 0x66FF99, 0xCFFFAF, 0x4FCF7F, 0xAFFFAF, 0x8FFFCF, 0xEFFFEF]))

    /// 画面共有や発表向け：背景は真っ黒、文字は真っ白、色ははっきり
    public static let highContrast = Theme(
        name: "ハイコントラスト",
        foreground: hex(0xFFFFFF), background: hex(0x000000), cursor: hex(0xFFD700), selection: hex(0x0050B4),
        ansi: hexes([0x000000, 0xFF4040, 0x40FF40, 0xFFFF40, 0x4090FF, 0xFF60FF, 0x40FFFF, 0xFFFFFF,
                     0x808080, 0xFF8080, 0x80FF80, 0xFFFF80, 0x80B8FF, 0xFF99FF, 0x80FFFF, 0xFFFFFF]))

    public static let all: [Theme] = [.standard, .light, .navy, .retroGreen, .highContrast]
}
