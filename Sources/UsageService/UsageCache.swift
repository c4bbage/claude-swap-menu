import Foundation

/// Thread-safe usage cache with JSON persistence and memory mirror.
final class UsageCache: @unchecked Sendable {
    private let cacheDir: URL
    private let cacheFile: URL
    private var _entries: [String: CacheEntry]

    init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheDir = appSupport.appendingPathComponent("ClaudeSwapMenu", isDirectory: true)
        cacheFile = cacheDir.appendingPathComponent("usage_cache.json")
        _entries = [:]
    }

    func filePath() -> URL { cacheFile }

    func load() {
        do {
            let data = try Data(contentsOf: cacheFile)
            guard let file = try? JSONDecoder().decode(UsageCacheFile.self, from: data) else {
                _entries = [:]
                writeToDisk()
                return
            }
            _entries = file.entries
        } catch {
            _entries = [:]
            writeToDisk()
        }
    }

    func read(accountId: String) -> CacheEntry? {
        _entries[accountId]
    }

    func accountIds() -> [String] {
        Array(_entries.keys)
    }

    func write(accountId: String, snapshot: UsageSnapshot, fetchedAt: Int64, sourceFresh: Bool = true) {
        _entries[accountId] = CacheEntry(snapshot: snapshot, fetchedAt: fetchedAt, sourceFresh: sourceFresh)
        writeToDisk()
    }

    func remove(accountId: String) {
        _entries.removeValue(forKey: accountId)
        writeToDisk()
    }

    private func writeToDisk() {
        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: cacheDir.path) {
                try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: cacheDir.path)
            }

            let file = UsageCacheFile(version: 1, entries: _entries)
            let data = try JSONEncoder().encode(file)
            try data.write(to: cacheFile, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: cacheFile.path)
        } catch {
        }
    }
}
