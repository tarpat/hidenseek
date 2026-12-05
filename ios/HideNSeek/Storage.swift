import Foundation

/// Everything for one game lives in Documents/Games/<CODE>/ on this phone:
/// chat.json, media/, track.jsonl, snapshot.json, results.json.
enum GameFiles {
    static var root: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Games")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func dir(_ code: String) -> URL {
        let u = root.appendingPathComponent(code.uppercased())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func mediaDir(_ code: String) -> URL {
        let u = dir(code).appendingPathComponent("media")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func delete(_ code: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent(code.uppercased())) }
    static func hasResults(_ code: String) -> Bool { FileManager.default.fileExists(atPath: dir(code).appendingPathComponent("results.json").path) }

    static func loadMessages(_ code: String) -> [LocalMessage] {
        guard let d = try? Data(contentsOf: dir(code).appendingPathComponent("chat.json")) else { return [] }
        return (try? JSONDecoder().decode([LocalMessage].self, from: d)) ?? []
    }
    static func saveMessages(_ code: String, _ m: [LocalMessage]) {
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: dir(code).appendingPathComponent("chat.json"), options: .atomic) }
    }
    static func folderSize(_ code: String) -> Int64 {
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: dir(code), includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return total
    }
}

/// The phone's full-resolution route for the current game. Survives an app kill, and is re-uploaded
/// to the server after dropouts or a server restart (the server tells us how many points it has).
final class TrackBuffer {
    private(set) var points: [[Double]] = []  // [t(ms, server clock), lat, lng, speed, accuracy]
    var sentCount = 0
    private var journalURL: URL?
    private var savedCount = 0
    private var journalEnd: UInt64?

    func load(code: String) {
        reset()
        let directory = GameFiles.dir(code)
        let url = directory.appendingPathComponent("track.jsonl")
        let decoder = JSONDecoder()
        if let legacy = try? Data(contentsOf: directory.appendingPathComponent("track.json")),
            let previous = try? decoder.decode([[Double]].self, from: legacy)
        {
            points = previous
        }
        journalURL = url
        if FileManager.default.fileExists(atPath: url.path) {
            guard let journal = try? Data(contentsOf: url) else { return }
            var offset: UInt64 = 0
            // Each complete line is a batch. Ignore a partial tail left by an interrupted write.
            for line in journal.split(separator: 0x0A, omittingEmptySubsequences: false).dropLast() {
                guard let batch = try? decoder.decode([[Double]].self, from: Data(line)) else { break }
                points.append(contentsOf: batch)
                offset += UInt64(line.count + 1)
            }
            journalEnd = offset
        } else {
            journalEnd = 0
        }
        savedCount = points.count
    }

    func append(_ p: [Double]) { points.append(p) }

    func saveIfNeeded() {
        guard let journalURL, let journalEnd, savedCount < points.count,
            var data = try? JSONEncoder().encode(Array(points[savedCount...]))
        else { return }
        data.append(0x0A)
        if !FileManager.default.fileExists(atPath: journalURL.path) {
            guard journalEnd == 0, FileManager.default.createFile(atPath: journalURL.path, contents: nil) else { return }
        }
        do {
            let handle = try FileHandle(forWritingTo: journalURL)
            defer { try? handle.close() }
            let length = try handle.seekToEnd()
            guard length >= journalEnd else { return }
            if length > journalEnd { try handle.truncate(atOffset: journalEnd) }
            try handle.seek(toOffset: journalEnd)
            try handle.write(contentsOf: data)
            self.journalEnd = journalEnd + UInt64(data.count)
            savedCount = points.count
        } catch {
            // Keep the uncommitted points for the next checkpoint.
        }
    }

    func reset() {
        points = []
        sentCount = 0
        journalURL = nil
        journalEnd = nil
        savedCount = 0
    }
}

/// Latest encrypted game snapshot from the server. We can't read it; we only hand it back after a server restart.
enum SnapshotStore {
    private struct Snap: Codable {
        var version: Int
        var blob: String
    }
    static func save(code: String, version: Int, blob: String) {
        if let d = try? JSONEncoder().encode(Snap(version: version, blob: blob)) {
            try? d.write(to: GameFiles.dir(code).appendingPathComponent("snapshot.json"), options: .atomic)
        }
    }
    static func load(code: String) -> (version: Int, blob: String)? {
        guard let d = try? Data(contentsOf: GameFiles.dir(code).appendingPathComponent("snapshot.json")),
            let s = try? JSONDecoder().decode(Snap.self, from: d)
        else { return nil }
        return (s.version, s.blob)
    }
    static func delete(code: String) { try? FileManager.default.removeItem(at: GameFiles.dir(code).appendingPathComponent("snapshot.json")) }
}

struct PastGame: Identifiable {
    var id: String { code }
    var code: String
    var endedAt: Date
    var winner: String?
    var bytes: Int64
}

/// Past games are just game folders that have a results.json. Everything stays on this phone.
enum HistoryStore {
    static func save(results: Results, code: String) {
        if let d = try? JSONEncoder().encode(results) { try? d.write(to: GameFiles.dir(code).appendingPathComponent("results.json"), options: .atomic) }
    }
    static func load(code: String) -> Results? {
        guard let d = try? Data(contentsOf: GameFiles.dir(code).appendingPathComponent("results.json")) else { return nil }
        return try? JSONDecoder().decode(Results.self, from: d)
    }
    static func list() -> [PastGame] {
        let codes = (try? FileManager.default.contentsOfDirectory(atPath: GameFiles.root.path)) ?? []
        return codes.compactMap { code -> PastGame? in
            guard let r = load(code: code) else { return nil }
            return PastGame(code: code, endedAt: Date(timeIntervalSince1970: r.endedAt / 1000), winner: r.winner, bytes: GameFiles.folderSize(code))
        }.sorted { $0.endedAt > $1.endedAt }
    }
}
