import Foundation

nonisolated enum RemoteSessionPath {
    /// 原地替换当前会话路由；找不到时追加，保证新建的会话不丢。
    static func replacingCurrent(
        in path: [ComputerRoute],
        currentID: String,
        with session: RemoteSession
    ) -> [ComputerRoute] {
        guard let index = path.lastIndex(where: { route in
            if case .session(let s) = route { return s.id == currentID }
            return false
        }) else {
            return path + [.session(session)]
        }
        var updated = path
        updated[index] = .session(session)
        return updated
    }
}
