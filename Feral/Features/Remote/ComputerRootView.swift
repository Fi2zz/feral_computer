import SwiftUI

/// Computer 模式的导航栈：项目列表 → 项目会话列表 → 远程会话详情。
struct ComputerRootView: View {
    let store: RemoteMonitorStore?
    let isActive: Bool
    @Binding var showsCatchUp: Bool
    @Binding var path: [ComputerRoute]
    let onRepair: () -> Void
    let onAddComputer: () -> Void

    var body: some View {
        NavigationStack(path: $path) {
            RemoteComputerRootView(
                store: store,
                isActive: isActive,
                showsCatchUp: $showsCatchUp,
                onOpenProject: { path.append(.project($0)) },
                onOpenSession: { path.append(.session($0)) },
                onRepair: onRepair,
                onAddComputer: onAddComputer
            )
            .navigationDestination(for: ComputerRoute.self) { route in
                if let store {
                    switch route {
                    case .project(let project):
                        RemoteSessionListView(
                            store: store,
                            project: project,
                            showsCatchUp: $showsCatchUp,
                            onOpenSession: { path.append(.session($0)) },
                            onRepair: onRepair
                        )
                    case .session(let session):
                        RemoteSessionView(
                            store: store,
                            session: session,
                            onRepair: onRepair,
                            onSessionCreated: { created in
                                path = RemoteSessionPath.replacingCurrent(
                                    in: path, currentID: session.id, with: created
                                )
                            }
                        )
                    }
                }
            }
        }
        // 激活任务挂在导航栈上：推入会话页时列表根页会消失，
        // 挂在根页上会在返回时重新执行并触发重连。
        .task(id: RemoteComputerRootView.ActivationKey(
            active: isActive,
            serverID: store?.server.id
        )) {
            guard let store else { return }
            if isActive {
                await store.activate()
                await store.loadProjects()
            } else {
                await store.setVisible(false)
            }
        }
    }
}
