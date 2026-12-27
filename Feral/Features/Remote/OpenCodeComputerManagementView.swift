import SwiftUI

/// OpenCode 已配对电脑管理：切换、移除或添加电脑。
struct OpenCodeComputerManagementView: View {
    let computers: [RemoteServer]
    let computerStatuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelect: (RemoteServer) -> Void
    let onRemove: (RemoteServer) -> Void
    let onAdd: () -> Void

    var body: some View {
        List {
            RemoteComputersSettingsSection(
                title: "已配对电脑",
                provider: .opencode,
                computers: computers,
                statuses: computerStatuses,
                currentComputerID: currentComputerID,
                onSelect: onSelect,
                onRemove: onRemove,
                onAdd: onAdd
            )
        }
        .navigationTitle("OpenCode 电脑管理")
        .navigationBarTitleDisplayMode(.inline)
    }
}
