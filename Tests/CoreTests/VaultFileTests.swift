import Foundation
import Testing
@testable import claude_swap_menu

/// accounts.json 的向前/向后兼容：`lastCredentialChangeAt` 是后加的键。
struct VaultFileCodingTests {

    /// 老版本写下的文件没有这个键，必须照常解码——解不出来会走 `readVaultFile` 的
    /// 损坏分支，把用户整个账号库改名成 .corrupted 再建一个空的，代价远超这个字段本身。
    @Test func decodesLegacyFileWithoutTheNewKey() throws {
        let json = Data("""
        {"version":1,"currentId":"abc","accounts":[]}
        """.utf8)
        let file = try JSONDecoder().decode(AccountVaultFile.self, from: json)
        #expect(file.currentId == "abc")
        #expect(file.lastCredentialChangeAt == nil)
    }

    @Test func roundTripsTheNewKey() throws {
        let file = AccountVaultFile(version: 1, currentId: "abc", accounts: [], lastCredentialChangeAt: 1_787_641_346_000)
        let data = try JSONEncoder().encode(file)
        let back = try JSONDecoder().decode(AccountVaultFile.self, from: data)
        #expect(back.lastCredentialChangeAt == 1_787_641_346_000)
    }
}
