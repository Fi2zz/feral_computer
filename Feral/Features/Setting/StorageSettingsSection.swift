import FeralSharedCore
import SwiftUI

/// 设置页「存储」分组：远程缓存占用与清理。
struct StorageSettingsSection: View {
    @State private var remoteBytes: Int?
    @State private var refreshToken = 0
    @State private var isConfirmingCacheClear = false

    var body: some View {
        Section {
            LabeledContent("远程缓存", value: remoteText)
            Button("清理远程缓存", role: .destructive) {
                isConfirmingCacheClear = true
            }
            .accessibilityIdentifier("storage.clearRemoteCache")
        } header: {
            Text("存储")
        } footer: {
            Text("清理远程缓存不会删除未发送的消息。")
        }
        .task(id: refreshToken) {
            remoteBytes = await Task.detached { RemoteCache.totalSize() }.value
        }
        .confirmationDialog("清理远程缓存？", isPresented: $isConfirmingCacheClear) {
            Button("清理", role: .destructive) {
                RemoteCache.clearAllCaches()
                refreshToken += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除各电脑的会话展示缓存，未发送的消息会保留。")
        }
    }

    private var remoteText: String {
        remoteBytes.map(StorageFormat.text(for:)) ?? "计算中…"
    }
}
