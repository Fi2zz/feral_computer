import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@Suite("Home provider 分段切换")
@MainActor
struct ComputerProviderSwitchTests {
    private func server(_ id: String, _ provider: RemoteProvider) -> RemoteServer {
        RemoteServer(
            id: id,
            name: id,
            url: "http://127.0.0.1:4096",
            token: "t",
            provider: provider
        )
    }

    @Test("分段顺序与文案固定为 Kimi Code / Opencode")
    func orderAndTitles() {
        #expect(ComputerProviderSwitch.orderedProviders == [.kimiCode, .opencode])
        #expect(ComputerProviderSwitch.title(for: .kimiCode) == "Kimi Code")
        #expect(ComputerProviderSwitch.title(for: .opencode) == "Opencode")
    }

    @Test("目标电脑优先取 preferred，其次取该 provider 第一台，没有则 nil")
    func targetResolution() {
        let k1 = server("k1", .kimiCode)
        let oc1 = server("oc1", .opencode)
        let oc2 = server("oc2", .opencode)
        let all = [oc1, k1, oc2]

        #expect(ComputerProviderSwitch.target(computers: all, provider: .opencode, preferredID: nil) == oc1)
        #expect(ComputerProviderSwitch.target(computers: all, provider: .opencode, preferredID: "oc2") == oc2)
        #expect(ComputerProviderSwitch.target(computers: all, provider: .kimiCode, preferredID: "oc2") == k1)
        #expect(ComputerProviderSwitch.target(computers: [k1], provider: .opencode, preferredID: nil) == nil)
    }

    @Test("模型切换分段后选中该 provider 电脑并记住上次选择")
    func modelRemembersLastUsedPerProvider() throws {
        let k1 = server("k1", .kimiCode)
        let oc1 = server("oc1", .opencode)
        let oc2 = server("oc2", .opencode)
        let service = "com.fi2zz.feral.remote-servers.provider-test.\(UUID().uuidString)"
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }
        try store.save([oc1, k1, oc2])
        let suiteName = "feral.provider-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = ComputerHomeModel(
            serverStore: store,
            defaults: defaults,
            statusStore: RemoteComputerStatusStore(api: FakeRemoteAPI())
        )
        model.start()
        #expect(model.selectedProvider == .opencode)
        #expect(model.currentComputerID == "oc1")

        model.selectProvider(.kimiCode)
        #expect(model.selectedProvider == .kimiCode)
        #expect(model.currentComputerID == "k1")
        #expect(model.store?.server.id == "k1")
        #expect(defaults.string(forKey: "feral.remote.currentComputerID") == "k1")

        model.select(oc2)
        #expect(model.selectedProvider == .opencode)
        model.selectProvider(.kimiCode)
        model.selectProvider(.opencode)
        #expect(model.currentComputerID == "oc2")
        #expect(model.store?.server.id == "oc2")
    }

    @Test("切到未配置电脑的 provider 清空 store，切回可恢复")
    func emptyProviderClearsStoreAndRestores() throws {
        let oc1 = server("oc1", .opencode)
        let service = "com.fi2zz.feral.remote-servers.provider-empty.\(UUID().uuidString)"
        let store = RemoteServerStore(service: service)
        defer { try? KeychainStore.delete(service: service, account: "servers") }
        try store.save([oc1])
        let suiteName = "feral.provider-empty.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = ComputerHomeModel(
            serverStore: store,
            defaults: defaults,
            statusStore: RemoteComputerStatusStore(api: FakeRemoteAPI())
        )
        model.start()
        #expect(model.store?.server.id == "oc1")

        model.selectProvider(.kimiCode)
        #expect(model.selectedProvider == .kimiCode)
        #expect(model.store == nil)

        model.selectProvider(.opencode)
        #expect(model.selectedProvider == .opencode)
        #expect(model.store?.server.id == "oc1")
        #expect(model.currentComputerID == "oc1")
    }
}
