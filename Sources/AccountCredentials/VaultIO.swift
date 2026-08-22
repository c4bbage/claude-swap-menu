import Foundation

enum VaultIOError: LocalizedError, Sendable {
    case directoryCreationFailed
    case fileWriteFailed
    case fileReadFailed(String)
    case corruptedFile

    var errorDescription: String? {
        switch self {
        case .directoryCreationFailed: return "Failed to create account data directory"
        case .fileWriteFailed: return "Failed to write accounts.json"
        case .fileReadFailed(let reason): return "Failed to read accounts.json: \(reason)"
        case .corruptedFile: return "accounts.json is corrupted; will rebuild empty vault"
        }
    }
}

enum VaultIO {
    static let securityBin = "/usr/bin/security"
    static let keychainService = "Claude Code-credentials"
    static let keychainAccount: String = {
        ProcessInfo.processInfo.environment["USER"] ?? "claude-code-user"
    }()
}

enum VaultPath {
    static func vaultDirectory() throws -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("ClaudeSwapMenu")
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                FileAttributeKey.posixPermissions: 0o700
            ])
        }
        return dir
    }

    static func accountsFileURL() throws -> URL {
        try vaultDirectory().appendingPathComponent("accounts.json")
    }
}

func readVaultFile() throws -> AccountVaultFile {
    let url = try VaultPath.accountsFileURL()
    let fm = FileManager.default

    guard fm.fileExists(atPath: url.path) else {
        try writeVaultFile(.empty)
        return .empty
    }

    let data: Data
    do {
        data = try Data(contentsOf: url)
    } catch {
        throw VaultIOError.fileReadFailed("\(error.localizedDescription)")
    }

    do {
        let file = try JSONDecoder().decode(AccountVaultFile.self, from: data)
        return file
    } catch {
        let backupPath = url.path + ".corrupted"
        try? fm.moveItem(at: url, to: URL(fileURLWithPath: backupPath))
        try writeVaultFile(.empty)
        return .empty
    }
}

func writeVaultFile(_ file: AccountVaultFile) throws {
    let url = try VaultPath.accountsFileURL()
    let data = try JSONEncoder().encode(file)
    try data.write(to: url, options: .atomic)

    try? FileManager.default.setAttributes(
        [FileAttributeKey.posixPermissions: 0o600],
    ofItemAtPath: url.path)
}
