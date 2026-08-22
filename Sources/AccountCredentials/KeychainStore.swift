import Foundation

enum KeychainError: LocalizedError, Sendable {
    case itemNotFound
    case readFailed(String)
    case writeFailed(String)
    case deleteFailed(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .itemNotFound: return "Keychain item not found (errSecItemNotFound)"
        case .readFailed(let msg): return "Keychain read failed: \(msg)"
        case .writeFailed(let msg): return "Keychain write failed: \(msg)"
        case .deleteFailed(let msg): return "Keychain delete failed: \(msg)"
        case .timeout: return "Keychain operation timed out"
        }
    }
}

struct KeychainStore: Sendable {
    private let service: String
    private let account: String

    init(service: String = VaultIO.keychainService, account: String = VaultIO.keychainAccount) {
        self.service = service
        self.account = account
    }

    func readBlob() throws -> [String: Any] {
        let (status, output, stderr) = runSecurity(
            arguments: ["find-generic-password", "-s", service, "-a", account, "-w"]
        )

        guard status == 0 else {
            if status == 44 { throw KeychainError.itemNotFound }
            throw KeychainError.readFailed("\(status): \(stderr)")
        }

        guard let data = output, !data.isEmpty else {
            throw KeychainError.readFailed("empty output")
        }

        let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed = trimmed, !trimmed.isEmpty else {
            throw KeychainError.readFailed("empty string output")
        }

        return try Self.parseJson(trimmed)
    }

    func writeBlob(_ blob: [String: Any]) throws {
        let jsonStr = try Self.serializeJson(blob)
        let line = "add-generic-password -U -s \(kcQuote(service)) -a \(kcQuote(account)) -w \(kcQuote(jsonStr))\n"

        let (status, _, stderr) = runSecurityStdin(line)
        guard status == 0 else {
            throw KeychainError.writeFailed("\(status): \(stderr)")
        }
    }

    /// 44 = errSecItemNotFound：本来就没有，视为删除成功（幂等）。
    func deleteItem() throws {
        let (status, _, stderr) = runSecurity(arguments: ["delete-generic-password", "-s", service, "-a", account])
        guard status == 0 || status == 44 else {
            throw KeychainError.deleteFailed("\(status): \(stderr)")
        }
    }

    private func kcQuote(_ s: String) -> String {
        precondition(!s.contains("\n") && !s.contains("\r"), "Quoted value must not contain newlines")
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func runSecurity(arguments: [String]) -> (status: Int32, output: Data?, stderr: String) {
        let p = Process()
        p.executableURL = URL(filePath: VaultIO.securityBin)
        p.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        p.standardOutput = outputPipe
        p.standardError = errorPipe

        do {
            try p.run()
        } catch {
            return (-1, nil, "process failed to start: \(error.localizedDescription)")
        }

        let timeoutTask = Self.makeWatchdog(for: p)

        p.waitUntilExit()
        timeoutTask.cancel()

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrStr = String(data: stderrData, encoding: .utf8) ?? ""

        return (p.terminationStatus, output, stderrStr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 超时看门狗：SIGINT → SIGTERM → SIGKILL 逐级升级。
    ///
    /// 只发 SIGINT 是不够的：`security` 卡在钥匙串授权对话框上时不一定响应，
    /// 而调用方的 `waitUntilExit()` 是无条件阻塞的 —— 一旦不退出，
    /// 整个 `KeychainAccessActor` 会被这次读卡死，后续切换/导入全部排队（audit P2-17）。
    private static func makeWatchdog(for p: Process) -> Task<Void, Never> {
        Task.detached {
            try? await Task.sleep(for: .seconds(10))
            guard p.isRunning else { return }
            p.interrupt()

            try? await Task.sleep(for: .seconds(2))
            guard p.isRunning else { return }
            p.terminate()

            try? await Task.sleep(for: .seconds(2))
            guard p.isRunning else { return }
            kill(p.processIdentifier, SIGKILL)
        }
    }

    private func runSecurityStdin(_ input: String) -> (status: Int32, output: Data?, stderr: String) {
        let p = Process()
        p.executableURL = URL(filePath: VaultIO.securityBin)
        p.arguments = ["-i"]

        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        p.standardInput = inputPipe
        p.standardOutput = outputPipe
        p.standardError = errorPipe

        do {
            try p.run()
            inputPipe.fileHandleForWriting.write(Data(input.utf8))
            inputPipe.fileHandleForWriting.closeFile()
        } catch {
            return (-1, nil, "process failed to start: \(error.localizedDescription)")
        }

        let timeoutTask = Self.makeWatchdog(for: p)

        p.waitUntilExit()
        timeoutTask.cancel()

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrStr = String(data: stderrData, encoding: .utf8) ?? ""

        return (p.terminationStatus, output, stderrStr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseJson(_ str: String) throws -> [String: Any] {
        guard let data = str.data(using: .utf8) else {
            throw KeychainError.readFailed("invalid encoding")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KeychainError.readFailed("not valid JSON object")
        }
        return json
    }

    private static func serializeJson(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: .sortedKeys)
        guard let str = String(data: data, encoding: .utf8) else {
            throw KeychainError.writeFailed("failed to serialize JSON")
        }
        return str
    }
}
