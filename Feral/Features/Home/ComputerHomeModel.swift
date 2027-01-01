import Foundation
import Observation

/// Home 的持久状态：电脑列表、当前 provider / 电脑选择、连接 store、状态快照和导航栈。
/// 切换电脑或 provider 时自动清空导航栈，调用方只关心选择本身。
@MainActor
@Observable
final class ComputerHomeModel {
    private static let currentComputerKey = "feral.remote.currentComputerID"

    private let serverStore: RemoteServerStore
    private let defaults: UserDefaults
    private let makeStore: @MainActor (RemoteServer) -> RemoteMonitorStore
    private(set) var computers: [RemoteServer] = []
    private(set) var currentComputerID: String?
    private(set) var selectedProvider: RemoteProvider = .kimiCode
    private(set) var store: RemoteMonitorStore?
    let statusStore: RemoteComputerStatusStore
    private var pendingDisconnectTask: Task<Void, Never>?

    private var lastComputerIDs: [RemoteProvider: String] = [:]

    var path: [ComputerRoute] = []

    init(
        serverStore: RemoteServerStore = RemoteServerStore(),
        defaults: UserDefaults = .standard,
        statusStore: RemoteComputerStatusStore? = nil,
        makeStore: @escaping @MainActor (RemoteServer) -> RemoteMonitorStore = { RemoteMonitorStore(server: $0) }
    ) {
        self.serverStore = serverStore
        self.defaults = defaults
        self.statusStore = statusStore ?? RemoteComputerStatusStore()
        self.makeStore = makeStore
        self.currentComputerID = defaults.string(forKey: Self.currentComputerKey)
    }

    var currentComputer: RemoteServer? {
        ComputerSelection.current(computers: computers, id: currentComputerID)
    }

    /// 当前 provider 分段下要展示的电脑：当前选中项属于该分段时优先，否则取该分段上次/首台。
    private var activeComputer: RemoteServer? {
        if let current = currentComputer, current.provider == selectedProvider {
            return current
        }
        return ComputerProviderSwitch.target(
            computers: computers,
            provider: selectedProvider,
            preferredID: lastComputerIDs[selectedProvider]
        )
    }

    /// 启动时读取列表并建立当前电脑的连接；分段跟随初始选中的电脑，默认 Kimi Code。
    func start() {
        load()
        selectedProvider = currentComputer?.provider ?? .kimiCode
        if let currentComputer {
            lastComputerIDs[currentComputer.provider] = currentComputer.id
        }
        prepareStore()
    }

    /// 切换 provider 分段：优先切回该 provider 上次选过的电脑，无记录取第一台；未配置则清空连接。
    func selectProvider(_ provider: RemoteProvider) {
        selectedProvider = provider
        load()
        if let target = ComputerProviderSwitch.target(
            computers: computers,
            provider: provider,
            preferredID: lastComputerIDs[provider]
        ) {
            currentComputerID = target.id
            lastComputerIDs[provider] = target.id
            persistCurrentComputer()
        }
        path = []
        prepareStore()
    }

    func select(_ server: RemoteServer) {
        load()
        if !computers.contains(where: { $0.id == server.id }) {
            // Keychain 刚写入或读取失败时仍保证选中项可见，避免 currentComputer 回退到旧首项。
            computers.append(server)
        }
        selectedProvider = server.provider
        lastComputerIDs[server.provider] = server.id
        currentComputerID = server.id
        persistCurrentComputer()
        path = []
        prepareStore()
    }

    func add(_ server: RemoteServer) {
        select(server)
    }

    func remove(_ server: RemoteServer) {
        do {
            _ = try serverStore.remove(id: server.id)
        } catch {
            // 配对信息没删掉就留着缓存，免得电脑还在列表里、缓存却没了。
            return
        }
        RemoteCache(serverID: server.id).clear()
        load()
        path = []
        prepareStore()
    }

    /// 重新读取 Keychain 中的电脑列表并同步当前 store（设备管理改名/移除/停用/切换后调用）。
    func reloadComputers() {
        load()
        if let activeComputer {
            currentComputerID = activeComputer.id
            persistCurrentComputer()
        } else if !computers.contains(where: { $0.id == currentComputerID ?? "" }) {
            currentComputerID = computers.first?.id
            persistCurrentComputer()
        }
        prepareStore()
        refreshStatuses()
    }

    func refreshStatuses() {
        let targets = activeComputer.map { [$0] } ?? []
        _Concurrency.Task {
            await statusStore.refresh(servers: targets)
        }
    }

    private func load() {
        do {
            computers = try serverStore.load()
            reconcileCurrentComputer()
        } catch {
            // 保留上一次的列表与选择；一次钥匙串读取失败不等于没有电脑。
        }
    }

    private func reconcileCurrentComputer() {
        if let currentComputerID, computers.contains(where: { $0.id == currentComputerID }) {
            return
        }
        currentComputerID = computers.first?.id
        persistCurrentComputer()
    }

    private func persistCurrentComputer() {
        if let currentComputerID {
            defaults.set(currentComputerID, forKey: Self.currentComputerKey)
        } else {
            defaults.removeObject(forKey: Self.currentComputerKey)
        }
    }

    private func prepareStore() {
        let target = activeComputer
        if let current = store, current.server.id == target?.id { return }
        let oldStore = store
        let previousBarrier = pendingDisconnectTask
        oldStore?.beginShutdown()
        let next = target.map { makeStore($0) }
        if oldStore != nil || previousBarrier != nil {
            let barrier = _Concurrency.Task { @MainActor in
                await previousBarrier?.value
                await oldStore?.shutdown()
            }
            next?.setConnectBarrier(barrier)
            pendingDisconnectTask = barrier
        }
        store = next
    }
}
