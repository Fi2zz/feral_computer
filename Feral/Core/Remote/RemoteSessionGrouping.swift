import Foundation

/// 电脑页按项目归类的会话组。
nonisolated struct RemoteSessionProjectGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let directory: String
    let sessions: [RemoteSession]
}

nonisolated enum RemoteSessionGrouping {
    /// 组顺序按项目第一次出现的位置；置顶项目保持原有相对顺序排在最前。
    static func groups(
        sessions: [RemoteSession],
        projects: [RemoteProject],
        pinnedProjects: Set<String> = []
    ) -> [RemoteSessionProjectGroup] {
        var order: [String] = []
        var buckets: [String: [RemoteSession]] = [:]

        for session in sessions {
            let key = groupKey(for: session)
            if buckets[key] == nil {
                order.append(key)
            }
            buckets[key, default: []].append(session)
        }

        let groups = order.map { key in
            let project = projects.first { $0.id == key }
            let sessions = buckets[key] ?? []
            return RemoteSessionProjectGroup(
                id: key,
                name: project?.displayName ?? fallbackName(for: sessions),
                directory: project?.directory ?? sessions.first?.directory ?? "",
                sessions: sessions
            )
        }

        return groups.enumerated()
            .sorted { lhs, rhs in
                let leftPinned = pinnedProjects.contains(lhs.element.id)
                let rightPinned = pinnedProjects.contains(rhs.element.id)
                if leftPinned != rightPinned { return leftPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func groupKey(for session: RemoteSession) -> String {
        session.projectID.isEmpty ? session.directory : session.projectID
    }

    /// Catch Up 与归档互斥：归档模式优先，两层列表共用这一判断保证口径一致。
    static func isCatchUpActive(
        showsCatchUp: Bool,
        supportsUnread: Bool,
        showsArchived: Bool
    ) -> Bool {
        showsCatchUp && supportsUnread && !showsArchived
    }

    /// 两层列表第一层项目条目：已注册项目按服务器顺序在前（可含空项目），未归属会话按首次出现追加兜底组。
    static func projectEntries(
        sessions: [RemoteSession],
        projects: [RemoteProject],
        pinnedProjects: Set<String> = [],
        includeEmptyProjects: Bool = true
    ) -> [RemoteSessionProjectGroup] {
        var buckets: [String: [RemoteSession]] = [:]
        var allKeysInOrder: [String] = []
        for session in sessions {
            let key = groupKey(for: session)
            if buckets[key] == nil {
                allKeysInOrder.append(key)
            }
            buckets[key, default: []].append(session)
        }

        let knownIDs = Set(projects.map(\.id))
        var registered: [RemoteSessionProjectGroup] = []
        var seenProjectIDs: Set<String> = []
        for project in projects {
            guard seenProjectIDs.insert(project.id).inserted else { continue }
            let groupSessions = buckets[project.id] ?? []
            if !includeEmptyProjects && groupSessions.isEmpty { continue }
            registered.append(
                RemoteSessionProjectGroup(
                    id: project.id,
                    name: project.displayName,
                    directory: project.directory,
                    sessions: groupSessions
                )
            )
        }

        let fallback = allKeysInOrder
            .filter { !knownIDs.contains($0) }
            .map { key -> RemoteSessionProjectGroup in
                let bucket = buckets[key] ?? []
                return RemoteSessionProjectGroup(
                    id: key,
                    name: fallbackName(for: bucket),
                    directory: bucket.first?.directory ?? "",
                    sessions: bucket
                )
            }

        let base = registered + fallback
        return base.enumerated()
            .sorted { lhs, rhs in
                let leftPinned = pinnedProjects.contains(lhs.element.id)
                let rightPinned = pinnedProjects.contains(rhs.element.id)
                if leftPinned != rightPinned { return leftPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// 项目内会话列表：按 groupKey 过滤；仅当 supportsUnread 且开启 showsCatchUp 时收窄到未读或需关注会话。
    static func sessions(
        forGroupID groupID: String,
        in sessions: [RemoteSession],
        showsCatchUp: Bool = false,
        supportsUnread: Bool = false,
        attentionSessionIDs: Set<String> = []
    ) -> [RemoteSession] {
        let scoped = sessions.filter { groupKey(for: $0) == groupID }
        guard showsCatchUp && supportsUnread else { return scoped }
        return scoped.filter { $0.isUnread || attentionSessionIDs.contains($0.id) }
    }

    private static func fallbackName(for sessions: [RemoteSession]) -> String {
        guard let session = sessions.first else { return "会话" }
        let name = (session.directory as NSString).lastPathComponent
        return name.isEmpty ? session.directory : name
    }
}
