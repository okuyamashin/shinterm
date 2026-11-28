// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ShinTerm",
    platforms: [.macOS(.v13)],
    targets: [
        // PTY を扱う小さな C 関数（forkpty / ioctl は Swift から直接呼べないため）
        .target(name: "CPty", path: "Sources/CPty"),
        // 中身：シェル・解析器・仮想画面。UI には依存しない
        .target(name: "TermCore", dependencies: ["CPty"], path: "Sources/TermCore"),
        // 表示側 A：Mac のウィンドウ
        .executableTarget(name: "ShinTerm", dependencies: ["TermCore"], path: "Sources/ShinTerm"),
        // 中身の動作確認用（シェルなしで解析器にバイト列を流し込む）
        .executableTarget(name: "CoreCheck", dependencies: ["TermCore"], path: "Sources/CoreCheck"),
    ]
)
