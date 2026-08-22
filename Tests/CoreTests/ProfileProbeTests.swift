import Foundation
import Testing
@testable import claude_swap_menu

/// ProfileProbe 字段解析容错。
///
/// 早期用全 Optional 的 Codable struct 直连解析：官方字段名一旦对不上猜测的
/// snake_case，JSONDecoder 对全 Optional 类型会无声解码成功、所有字段清一色 nil——
/// 实测账号库里出现过 `profile: {}` + 永远 probePending，就是这个问题（不是网络失败）。
struct ProfileProbeTests {

    @Test func parsesSnakeCaseTopLevel() {
        let data = Data(#"{"email":"a@example.com","display_name":"Alice","account_id":"acc-1","subscription_tier":"max"}"#.utf8)
        let probed = ProfileProbe.parse(data)
        #expect(probed.accountId == "acc-1")
        #expect(probed.profile?.email == "a@example.com")
        #expect(probed.profile?.displayName == "Alice")
        #expect(probed.profile?.subscriptionTier == "max")
    }

    @Test func parsesCamelCaseTopLevel() {
        let data = Data(#"{"email":"b@example.com","displayName":"Bob","accountId":"acc-2"}"#.utf8)
        let probed = ProfileProbe.parse(data)
        #expect(probed.accountId == "acc-2")
        #expect(probed.profile?.email == "b@example.com")
        #expect(probed.profile?.displayName == "Bob")
    }

    @Test func parsesNestedContainer() {
        let data = Data(#"{"account":{"email":"c@example.com","id":"acc-3"}}"#.utf8)
        let probed = ProfileProbe.parse(data)
        #expect(probed.accountId == "acc-3")
        #expect(probed.profile?.email == "c@example.com")
    }

    /// 一个可用字段都解不出来时 profile 应该是 nil，不是全字段为空的占位 Profile——
    /// 这样 resolveIdentity 才能正确落入「探测失败」分支而不是误判成功。
    @Test func returnsNilProfileWhenNothingMatches() {
        let data = Data(#"{"unrelated_field":"value"}"#.utf8)
        let probed = ProfileProbe.parse(data)
        #expect(probed.accountId == nil)
        #expect(probed.profile == nil)
    }

    @Test func ignoresEmptyStringFields() {
        let data = Data(#"{"email":"","account_id":""}"#.utf8)
        let probed = ProfileProbe.parse(data)
        #expect(probed.accountId == nil)
        #expect(probed.profile == nil)
    }
}
