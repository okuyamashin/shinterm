import Foundation

/// ウインドウ 1 枚分のログの自動保存。
/// 「書類/ShinTerm Logs/日付/時刻.txt」に、画面から流れた行を文字だけで追記していく。
/// 日付が変わったら新しい日付のファイルに移り、前日までのファイルは gzip で圧縮する。
final class SessionLog {
    static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ShinTerm Logs", isDirectory: true)

    /// どこかのウインドウが書き込み中のファイル（圧縮しない）
    private static var openPaths = Set<String>()
    private static let compressQueue = DispatchQueue(label: "ShinTerm.log.compress", qos: .utility)

    private let started: Date
    private var handle: FileHandle?
    private var path: String?
    private var day = ""
    private var buffer = Data()
    private var flushScheduled = false

    init(started: Date = Date()) { self.started = started }

    func write(_ line: String) {
        let now = Date()
        let today = Self.dayString(now)
        if handle == nil || today != day {
            flush()
            open(day: today, time: handle == nil && day.isEmpty ? started : now)
        }
        buffer.append(Data((line + "\n").utf8))
        // 大量に流れてきても 1 行ずつ書き込まないよう、まとめて書く
        if buffer.count >= 64 * 1024 { flush() }
        else if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.flush() }
        }
    }

    func flush() {
        flushScheduled = false
        guard !buffer.isEmpty, let handle else { return }
        try? handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    func close() {
        flush()
        try? handle?.close()
        handle = nil
        if let path { Self.openPaths.remove(path) }
        path = nil
    }

    private func open(day today: String, time: Date) {
        let rotated = handle != nil
        close()
        day = today
        let fm = FileManager.default
        let dir = Self.root.appendingPathComponent(today, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let base = Self.format("HH-mm-ss", time)
        var url = dir.appendingPathComponent(base + ".txt")
        var n = 2
        while fm.fileExists(atPath: url.path) || Self.openPaths.contains(url.path) {
            url = dir.appendingPathComponent("\(base)-\(n).txt")
            n += 1
        }
        guard fm.createFile(atPath: url.path, contents: nil),
              let h = try? FileHandle(forWritingTo: url) else { return }
        handle = h
        path = url.path
        Self.openPaths.insert(url.path)
        if rotated { Self.compressOldDays() }
    }

    private static func dayString(_ d: Date) -> String { format("yyyy-MM-dd", d) }

    /// 和暦などの設定に左右されないよう、西暦・ASCII 数字で固定する
    private static func format(_ pattern: String, _ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = pattern
        return f.string(from: d)
    }

    /// 今日より前の日付のフォルダにある .txt を gzip で圧縮する（元のファイルは gzip が消す）。
    /// アプリの起動時と、日付が変わったときに呼ぶ。
    static func compressOldDays() {
        let today = dayString(Date())
        let busy = openPaths
        compressQueue.async {
            let fm = FileManager.default
            guard let days = try? fm.contentsOfDirectory(atPath: root.path) else { return }
            for d in days where d.count == 10 && d < today {
                let dir = root.appendingPathComponent(d, isDirectory: true)
                guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
                for name in files where name.hasSuffix(".txt") {
                    let p = dir.appendingPathComponent(name).path
                    if busy.contains(p) { continue }
                    let gz = Process()
                    gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                    gz.arguments = ["-f", p]
                    try? gz.run()
                    gz.waitUntilExit()
                }
            }
        }
    }
}
