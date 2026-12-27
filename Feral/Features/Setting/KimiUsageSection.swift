import KimiKit
import Observation
import SwiftUI

struct KimiSubscriptionSource: SubscriptionUsageSource {
    var client: KimiUsageClient = .init()
    var kapServerProvider: (@Sendable () async -> RemoteServer?)? = nil
    var kapUsageLoader: (@Sendable (RemoteServer) async throws -> KimiUsageSnapshot)? = nil

    init(
        client: KimiUsageClient = .init(),
        kapServerProvider: (@Sendable () async -> RemoteServer?)? = nil,
        kapUsageLoader: (@Sendable (RemoteServer) async throws -> KimiUsageSnapshot)? = nil
    ) {
        self.client = client
        self.kapServerProvider = kapServerProvider
        self.kapUsageLoader = kapUsageLoader
    }

    var unavailableMessage: String { "登录 Kimi 后可查看用量。" }

    func loadSubscriptionUsage() async throws -> SubscriptionUsageAvailability {
        let server = await kapServerProvider?()
        if let server {
            let loader = kapUsageLoader ?? { target in
                let bridge = KimiBridgeClient(server: target)
                return try await bridge.fetchKAPUsageSnapshot(server: target)
            }
            if let snapshot = try? await loader(server) {
                let mapped = Self.mappedAvailability(snapshot: snapshot)
                if case .available = mapped { return mapped }
            }
        }
        let region = server.flatMap { KimiRegionSupport.region(forServerURL: $0.url) }
        do {
            let snapshot = try await client.fetchSnapshot(region: region)
            let mapped = Self.mappedAvailability(snapshot: snapshot)
            guard case let .available(value) = mapped, !value.windows.isEmpty else {
                throw KimiUsageError.unsupported
            }
            return mapped
        } catch KimiUsageError.notLoggedIn {
            return .unavailable
        }
    }

    static func mappedAvailability(snapshot: KimiUsageSnapshot) -> SubscriptionUsageAvailability {
        func mapped(
            id: String, title: String, window: KimiUsageWindow?
        ) -> SubscriptionUsageWindow? {
            guard let window else { return nil }
            return SubscriptionUsageWindow(
                id: id,
                title: title,
                usedFraction: window.clampedFraction,
                resetsAt: window.resetsAt
            )
        }
        let windows = [
            mapped(id: "five-hour", title: "5 小时", window: snapshot.fiveHour),
            mapped(id: "weekly", title: "本周", window: snapshot.weekly),
            mapped(id: "monthly", title: "本月", window: snapshot.monthTotal),
            mapped(id: "month-code", title: "月度 Code 额度", window: snapshot.monthCode),
        ].compactMap { $0 }
        var extraLines: [SubscriptionUsageExtraLine] = []
        if let extra = snapshot.extraUsage {
            var details: [String] = []
            if let total = extra.totalText { details.append("总额 \(total)") }
            if let used = extra.monthlyUsedText { details.append("本月已用 \(used)") }
            if let limit = extra.monthlyChargeLimitText { details.append("月度限额 \(limit)") }
            extraLines.append(SubscriptionUsageExtraLine(
                id: "extra-usage",
                title: "加油包余额",
                value: extra.balanceText,
                detail: details.isEmpty ? nil : details.joined(separator: " · ")
            ))
        }
        guard !windows.isEmpty || !extraLines.isEmpty else {
            return .available(SubscriptionUsageSnapshot(windows: []))
        }
        return .available(SubscriptionUsageSnapshot(
            windows: windows,
            extraLines: extraLines,
            sourceDescription: snapshot.sourceDescription
        ))
    }
}

@MainActor
@Observable
final class KimiUsageModel {
    typealias SourceFactory = @Sendable (RemoteServer?) -> any SubscriptionUsageSource

    private(set) var state = UsageLoadState<SubscriptionUsageSnapshot>()
    private(set) var quotaHost: KimiQuotaCardHost?
    private(set) var source: any SubscriptionUsageSource = KimiSubscriptionSource()

    private let makeSource: SourceFactory
    private var lastComputers: [RemoteServer] = []
    private var lastCurrentComputerID: String?

    init(makeSource: @escaping SourceFactory = { server in
        KimiSubscriptionSource(kapServerProvider: { server })
    }) {
        self.makeSource = makeSource
    }

    func loadUsage(computers: [RemoteServer], currentComputerID: String?, resetting: Bool) async {
        lastComputers = computers
        lastCurrentComputerID = currentComputerID
        let server = Self.preferredKimiServer(computers: computers, currentComputerID: currentComputerID)
        let nextSource = makeSource(server)
        source = nextSource

        async let host = resolveQuotaHost(computers.filter { $0.provider == .kimiCode })
        await loadState(from: nextSource, resetting: resetting)
        let resolvedHost = await host
        guard !Task.isCancelled else { return }
        quotaHost = resolvedHost
    }

    func refreshUsage() async {
        await loadUsage(
            computers: lastComputers,
            currentComputerID: lastCurrentComputerID,
            resetting: false
        )
    }

    static func taskKey(reloadToken: Int, currentComputerID: String?, computers: [RemoteServer]) -> String {
        let servers = computers.filter { $0.provider == .kimiCode }
        return [
            String(reloadToken), currentComputerID ?? "",
            servers.map { "\($0.id):\($0.url)" }.joined(separator: ","),
        ].joined(separator: "|")
    }

    private func loadState(from nextSource: any SubscriptionUsageSource, resetting: Bool) async {
        if resetting { state.reset() }
        guard let refreshID = state.beginRefresh(replacing: resetting) else { return }
        defer { state.endRefresh(refreshID) }
        do {
            let availability = try await nextSource.loadSubscriptionUsage()
            guard state.isCurrent(refreshID) else { return }
            switch availability {
            case .available(let snapshot):
                state.succeed(snapshot)
            case .unavailable:
                state.markUnavailable()
            }
        } catch {
            guard state.isCurrent(refreshID) else { return }
            state.fail(error.localizedDescription)
        }
    }

    private static func preferredKimiServer(
        computers: [RemoteServer],
        currentComputerID: String?
    ) -> RemoteServer? {
        let kimi = computers.filter { $0.provider == .kimiCode }
        if let currentComputerID,
           let current = kimi.first(where: { $0.id == currentComputerID }) {
            return current
        }
        return kimi.first
    }

    private func resolveQuotaHost(_ servers: [RemoteServer]) async -> KimiQuotaCardHost? {
        guard !servers.isEmpty else { return nil }
        return await KimiQuotaResetCardAvailability.resolve(
            servers: servers,
            onlineDeviceIDs: { server in
                guard server.deviceID != nil, let origin = URL(string: server.url) else {
                    return nil
                }
                let client = KimiDeviceClient(session: .kimi, auth: .shared, relayOrigin: origin)
                guard let list = try? await client.devices() else { return nil }
                return Set(list.devices.filter(\.isOnline).map(\.deviceID))
            },
            gatesProvider: { server in
                let bridge = KimiBridgeClient(server: server)
                guard let meta = await bridge.kimiMeta(server: server) else { return nil }
                return meta.gates
            }
        )
    }
}

/// Kimi 订阅用量与额度重置卡的纯展示行，嵌入 `Section("Kimi Code")` 使用（不自带 .task）。
struct KimiUsageRows: View {
    let model: KimiUsageModel

    var body: some View {
        
        if let quotaHost = model.quotaHost {
            NavigationLink {
                QuotaResetCardsView(
                    server: quotaHost.server,
                    displayName: quotaHost.displayName,
                    embedded: true,
                    onQuotaRefreshed: {
                        Task { await model.refreshUsage() }
                    }
                )
            } label: {
                Label("查看额度重置卡", systemImage: "ticket")
            }
            .accessibilityIdentifier("kimi.quotaCards.entry")
        }
    
    SubscriptionUsageRows(
            state: model.state,
            source: model.source,
            refresh: { await model.refreshUsage() }
        )
    }
}
