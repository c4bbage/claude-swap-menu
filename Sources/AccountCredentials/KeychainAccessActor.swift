import Foundation

actor KeychainAccessActor {
    private let store: KeychainStore

    init(store: KeychainStore = KeychainStore()) {
        self.store = store
    }

    /// 返回官方 `claudeAiOauth` 整个原始 dict（包在 `AccountSecret` 里借用它已经
    /// 标好的 `@unchecked Sendable`，跨 actor 边界传 `[String: Any]` 需要这个），
    /// 不摘取字段——摘取会丢字段，见 `AccountSecret.raw` 的注释（切换账号后被强制
    /// 重新登录的根因就是丢字段）。
    func extractCurrentSession() async -> Result<AccountSecret, ImportError> {
        guard let blob = try? store.readBlob() else {
            return .failure(.probeFailed)
        }

        guard let claudeAiOauth = blob["claudeAiOauth"] as? [String: Any] else {
            return .failure(.probeFailed)
        }

        guard claudeAiOauth["accessToken"] is String, claudeAiOauth["refreshToken"] is String else {
            return .failure(.probeFailed)
        }

        return .success(AccountSecret(raw: claudeAiOauth))
    }

    func readModifyWriteClaudeAiOauth(_ newOAuth: [String: Any]) -> Result<Void, SwitchError> {
        var blob: [String: Any]

        do {
            blob = try store.readBlob()
        } catch {
            // 只有「确实没有这个 item」才允许按空 blob 重建。
            // 超时/读失败一律中止：继续写下去会把 mcpOAuth 等 sibling 一起抹掉（audit P2-16）。
            let isItemNotFound: Bool
            if let ke = error as? KeychainError, case .itemNotFound = ke {
                isItemNotFound = true
            } else {
                isItemNotFound = false
            }
            if isItemNotFound {
                blob = [:]
            } else {
                return .failure(.keychainReadFailed)
            }
        }

        // data-model §3: 切换账号保留 mcpOAuth（账号无关），丢弃旧账号级 sibling 避免错账号残留
        let mcpOAuth = blob["mcpOAuth"]
        blob = ["claudeAiOauth": newOAuth]
        if mcpOAuth != nil {
            blob["mcpOAuth"] = mcpOAuth
        }

        do {
            try store.writeBlob(blob)
            return .success(())
        } catch {
            return .failure(.keychainWriteFailed)
        }
    }
}
