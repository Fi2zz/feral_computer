import Foundation

nonisolated struct RemoteProjectRoute: Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let directory: String

    func resolvedName(in projects: [RemoteProject]) -> String {
        projects.first { $0.id == id }?.displayName ?? name
    }
}

nonisolated enum ComputerRoute: Hashable, Sendable {
    case project(RemoteProjectRoute)
    case session(RemoteSession)
}
