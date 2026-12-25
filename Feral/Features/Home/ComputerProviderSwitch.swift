import Foundation

/// Home 顶栏 provider 分段的顺序、文案与目标电脑解析。
enum ComputerProviderSwitch {
    static let orderedProviders: [RemoteProvider] = [.kimiCode, .opencode]

    static func title(for provider: RemoteProvider) -> String {
        switch provider {
        case .kimiCode: "Kimi Code"
        case .opencode: "Opencode"
        }
    }

    static func target(
        computers: [RemoteServer],
        provider: RemoteProvider,
        preferredID: String?
    ) -> RemoteServer? {
        let candidates = computers.filter { $0.provider == provider }
        if let preferredID, let match = candidates.first(where: { $0.id == preferredID }) {
            return match
        }
        return candidates.first
    }
}
