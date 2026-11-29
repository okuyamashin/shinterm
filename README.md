# ShinTerm

macOS 用の小さなターミナルアプリです。「ターミナルって自分で作れるのか？」を確かめるために作りました。

[English below](#english)

## 特徴

- **毎回、画面の全マスを描き直す**
  変わった所だけを描き直す最適化はしていません。全部描き直しても十分速く、描き直し漏れによる表示崩れが構造的に起きません。
- **中身と表示を分けている**
  シェル・解析器・仮想画面を持つ「中身」（`TermCore`）は UI に依存しません。表示側は、中身が渡す「全マスの内容」（`Frame`）を描き、キー入力を `Input` として渡すだけです。同じ中身のまま、表示側を Web ブラウザなどに差し替えることもできます。
- **日本語の扱い**
  - 全角は 2 マス、濁点などの結合文字は直前の文字と同じマス（macOS のファイル名の「か＋゛」形式にも対応）
  - 幅が曖昧な文字（○ ※ ① など）は 1 マス（macOS の `wcwidth` と同じ）。中身の設定で 2 マスにも変更可能
  - 日本語入力の変換中の文字は、毎回の描画でカーソル位置に重ねるだけ。確定すると次の描画で消える

## できること

- zsh などのログインシェルの起動（`TERM=xterm-256color`）
- 色（16 色・256 色・24 ビット）、太字、下線、反転
- vim・less などの全画面アプリ（代替画面、スクロール領域、行の挿入・削除）
- 過去ログのスクロール（最大約 1 万行）
- ログの自動保存：画面から流れた行を、色を除いた文字だけで「書類/ShinTerm Logs/日付/時刻.txt」に追記（ウインドウごとに 1 ファイル）
  - 自動で折り返された行は 1 行につなげる。ウインドウを閉じるときに画面に残っている分も書き出す
  - `clear` や Ctrl+L で消した内容も残る。vim などの全画面表示の中身は残さない
  - 日付が変わったら新しい日付のファイルに移り、前日までのファイルは gzip で圧縮（`zless` などで読める）
  - 画面に表示されたものはすべて残るので、コマンドに直接パスワードを書いた場合（`mysql -pパスワード` など）はそれも残る
- マウスでの範囲選択とコピー（ドラッグ／ダブルクリックで単語／トリプルクリックで行、⌘C）。自動で折り返された行はつなげてコピー
- ペースト（⌘V、bracketed paste 対応）
- ウィンドウのリサイズ（1 マス単位。シェルにも新しいサイズを通知）
  - 表示済みの行も新しい幅で折り返し直す（リフロー）。狭めて戻すと元の行に戻り、日本語は全角単位で折り返す
  - 高さを増やすと、過去ログの行が画面に戻る
- 複数ウインドウ（⌘N で新規、⌘W で閉じる）。ウインドウごとに別のシェル
- 文字の大きさの変更（⌘+ で大きく、⌘- で小さく、⌘0 で標準。JIS キーボードでは ⌘; でも大きく）
  - マス数は保ったままウインドウの方を大きくする。最後に選んだ大きさを覚える
- ウインドウごとのテーマ（表示 → テーマ）：デフォルト、ライト、ネイビー、グリーン（昔の端末風）、ハイコントラスト
  - テーマで変わるのは 16 色と標準の文字色・背景色・カーソル色・選択色。RGB で直接指定された色は変わらない

## まだできないこと

- タブ、ウインドウ内の画面分割、設定画面
- マウス操作のアプリへの受け渡し（vim のマウス操作など）
- 画像表示、URL のクリック

## 必要なもの

- macOS 13 以降
- Swift 5.9 以降（Xcode か Command Line Tools）

## ビルドと起動

```bash
./build-app.sh
open build/ShinTerm.app
```

## 中身の動作確認

シェルを起動せずに、中身にバイト列を直接流し込んで結果を確かめます（文字幅・結合文字・折り返し・範囲選択など）。

```bash
swift run CoreCheck
```

本物のシェルを起動して、サイズ変更がシェルに届くかも確かめる場合：

```bash
swift run CoreCheck --live
```

過去ログ約 1 万行のリフローにかかる時間を測る場合：

```bash
swift run -c release CoreCheck --perf
```

## 構成

| 場所 | 役割 |
|---|---|
| `Sources/TermCore/Interface.swift` | 中身と表示側の約束（`Frame` / `Cell` / `Input`） |
| `Sources/TermCore/CharWidth.swift` | 文字が何マスを占めるかの判定 |
| `Sources/TermCore/Screen.swift` | エスケープシーケンスの解析と仮想画面 |
| `Sources/TermCore/TerminalCore.swift` | シェルの起動、`Frame` の作成、キーのバイト列への変換、範囲選択、サイズ変更 |
| `Sources/TermCore/Theme.swift` | テーマ（16 色と標準色の表） |
| `Sources/CPty/` | 疑似端末（PTY）を扱う小さな C 関数 |
| `Sources/ShinTerm/TerminalView.swift` | 表示側：マス目の描画、キー入力、日本語入力、マウス |
| `Sources/ShinTerm/TerminalWindowController.swift` | ウインドウ 1 枚分（中身・文字の大きさ・テーマ） |
| `Sources/ShinTerm/SessionLog.swift` | ログの自動保存と、前日までのログの圧縮 |
| `Sources/ShinTerm/main.swift` | アプリ全体とメニュー |
| `Sources/CoreCheck/` | 中身の動作確認 |

## ライセンス

MIT

---

## English

ShinTerm is a small terminal emulator for macOS, built to find out how hard it really is to write one.

- **Redraws every cell on every update.** No partial-invalidation tricks, so stale-region rendering glitches can't happen.
- **Core and display are separate.** `TermCore` (PTY, parser, virtual screen) has no UI dependency. The display only draws a `Frame` (every cell of the grid) and sends `Input` events back, so the frontend could be swapped for a web page.
- **Careful CJK handling.** Wide characters take 2 cells, combining marks (including macOS NFD filenames) merge into the previous cell, ambiguous-width characters default to 1 cell like macOS `wcwidth`, and IME pre-edit text is simply overlaid on each redraw.

Build with `./build-app.sh` and run `open build/ShinTerm.app`. Run `swift run CoreCheck` for the core self-checks. Requires macOS 13+ and Swift 5.9+. The window resizes in whole-cell steps and reflows existing lines (CJK-aware). Multiple windows (⌘N), font size (⌘+ / ⌘- / ⌘0), a per-window theme (View → Theme), and automatic session logs: lines that scroll off are saved as plain text to `~/Documents/ShinTerm Logs/<date>/<time>.txt` (one file per window), and earlier days are gzipped. MIT licensed.
