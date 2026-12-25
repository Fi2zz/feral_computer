import FeralSharedCore
import SwiftUI

/// Computer-only 根页面：只展示远程电脑会话与电脑级操作。
struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var computer = ComputerHomeModel()
    @State private var isShowingSettings = false
    @State private var isRepairing = false
    @State private var isSearching = false
    @State private var showsCatchUp = false
    @State private var isControl = false
    @State private var isDiagnosing = false
    @State private var pendingRepairAfterDiagnostics = false

    var body: some View {
        @Bindable var computer = computer

        return ComputerRootView(
            store: computer.store,
            isActive: RemoteConnectionPolicy.isVisible(sceneActive: scenePhase == .active),
            showsCatchUp: $showsCatchUp,
            path: $computer.path,
            onRepair: { isRepairing = true },
            onAddComputer: { isShowingSettings = true }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if computer.path.isEmpty {
                rootTopBar
            }
        }
        .background(FeralTheme.chatBackground)
        .task { computer.start() }
        .sheet(isPresented: $isShowingSettings) {
            SettingSheet(
                computers: computer.computers,
                computerStatuses: computer.statusStore.statuses,
                currentComputerID: computer.currentComputer?.id,
                onSelectComputer: computer.select,
                onRemoveComputer: computer.remove,
                onAddComputer: computer.add,
                onRefreshComputers: computer.reloadComputers
            )
        }
        .sheet(isPresented: $isRepairing, onDismiss: {
            if let store = computer.store { _Concurrency.Task { await store.retry() } }
        }) {
            RemotePairingView(
                initialProvider: computer.currentComputer?.provider ?? .opencode,
                onDevicesChanged: computer.reloadComputers
            ) { server in
                isRepairing = false
                computer.add(server)
            }
        }
        .sheet(isPresented: $isSearching) {
            if let computerStore = computer.store {
                RemoteSessionSearchPanel(store: computerStore) { session in
                    isSearching = false
                    computer.path.append(session)
                }
            }
        }
        .sheet(isPresented: $isControl) {
            if let computerStore = computer.store {
                RemoteControlView(store: computerStore)
            }
        }
        .sheet(isPresented: $isDiagnosing, onDismiss: {
            if pendingRepairAfterDiagnostics {
                pendingRepairAfterDiagnostics = false
                isRepairing = true
            }
        }) {
            if let computerStore = computer.store {
                RemoteDiagnosticsView(
                    store: computerStore,
                    onRepair: {
                        pendingRepairAfterDiagnostics = true
                        isDiagnosing = false
                    }
                )
            }
        }
    }

    private var rootTopBar: some View {
        ChatTopBar {
            GlassCircleButton(
                systemImage: "magnifyingglass",
                label: "搜索电脑上的会话"
            ) {
                if computer.store != nil { isSearching = true }
            }
            .accessibilityIdentifier("remote.search")
            .disabled(computer.store == nil)

            Spacer(minLength: 8)
            providerPicker
            Spacer(minLength: 8)
            moreMenu
        }
    }

    private var providerPicker: some View {
        Picker(
            "电脑类型",
            selection: Binding(
                get: { computer.selectedProvider },
                set: { computer.selectProvider($0) }
            )
        ) {
            ForEach(ComputerProviderSwitch.orderedProviders, id: \.self) { provider in
                Text(ComputerProviderSwitch.title(for: provider)).tag(provider)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("home.provider.segmented")
    }

    private var moreMenu: some View {
        Menu {
            Button {
                isShowingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            computerMoreItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
        .accessibilityIdentifier("home.more")
    }

    @ViewBuilder
    private var computerMoreItems: some View {
        if let store = computer.store {
            Button {
                isControl = true
            } label: {
                Label("电脑控制", systemImage: "slider.horizontal.3")
            }
            if store.capabilities.readReceipts {
                Button {
                    showsCatchUp.toggle()
                } label: {
                    Label("Catch Up", systemImage: showsCatchUp ? "bell.fill" : "bell")
                }
            }

            Button(store.showsArchived ? "显示进行中" : "显示归档") {
                _Concurrency.Task { await store.setShowsArchived(!store.showsArchived) }
            }

            Button {
                isDiagnosing = true
            } label: {
                Label("连接诊断", systemImage: "stethoscope")
            }

            Button {
                _Concurrency.Task { await store.retry() }
            } label: {
                Label("刷新连接", systemImage: "arrow.clockwise")
            }

            Divider()
        }

        if !computer.computers.isEmpty {
            Menu("切换电脑") {
                ForEach(computer.computers) { server in
                    Button {
                        computer.select(server)
                    } label: {
                        if server.id == computer.currentComputer?.id {
                            Label(server.displayName, systemImage: "checkmark")
                        } else {
                            Text(server.displayName)
                        }
                    }
                }
                Divider()
                Button("管理电脑…") { isShowingSettings = true }
            }
        }
    }
}
