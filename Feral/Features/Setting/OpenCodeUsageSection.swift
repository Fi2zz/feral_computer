import FeralSharedCore
import SwiftUI

typealias OpenCodeUsageLoadState = UsageLoadState<OpenCodeUsage>

/// OpenCode Go 订阅用量。
struct OpenCodeUsageSection: View {
    /// 登录状态变化时由设置页递增，触发重新读取。
    var reloadToken: Int = 0

    var body: some View {
        SubscriptionUsageSection(
            title: "订阅用量",
            footer: "OpenCode Go 订阅额度，数据来自服务端；预计期末按当前速度推算。",
            reloadToken: reloadToken,
            source: OpenCodeSubscriptionSource()
        )
    }
}
