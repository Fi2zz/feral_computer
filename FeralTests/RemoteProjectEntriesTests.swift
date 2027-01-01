import Foundation
import Testing

@testable import Feral

@Suite("远程项目列表条目与项目内筛选")
struct RemoteProjectEntriesTests {
    @Test("全部已注册项目含 0 会话都列出，未归属会话追加兜底组")
    func includesEmptyRegisteredProjectsAndFallbackGroups() {
        let projects = [
            project(id: "p_empty", name: "Empty", directory: "/work/empty"),
            project(id: "p1", name: "Feral", directory: "/work/feral"),
        ]
        let sessions = [
            session(id: "s1", projectID: "p1", directory: "/work/feral"),
            session(id: "s2", projectID: "", directory: "/tmp/scratch"),
        ]
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: sessions, projects: projects, includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p_empty", "p1", "/tmp/scratch"])
        #expect(groups.map(\.name) == ["Empty", "Feral", "scratch"])
        #expect(groups[0].sessions.isEmpty)
        #expect(groups[1].sessions.map(\.id) == ["s1"])
        #expect(groups[2].directory == "/tmp/scratch")
        #expect(groups[2].sessions.map(\.id) == ["s2"])

        let nonEmptyOnly = RemoteSessionGrouping.projectEntries(
            sessions: sessions, projects: projects, includeEmptyProjects: false
        )
        #expect(nonEmptyOnly.map(\.id) == ["p1", "/tmp/scratch"])
        #expect(RemoteSessionGrouping.projectEntries(
            sessions: [], projects: projects, includeEmptyProjects: false
        ).isEmpty)
    }

    @Test("projects 中重复 id 只产出一条，避免 ForEach 重复 identity")
    func deduplicatesProjectIDs() {
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [session(id: "s1", projectID: "p1", directory: "/a")],
            projects: [
                project(id: "p1", name: "First", directory: "/a"),
                project(id: "p1", name: "Dup", directory: "/a-copy"),
            ],
            includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p1"])
        #expect(groups.first?.name == "First")
        #expect(groups.first?.directory == "/a")
    }

    @Test("未注册 projectID 下不同目录的会话归同一个兜底组")
    func unregisteredProjectIDDifferentDirectoriesShareOneFallbackGroup() {
        let a = session(id: "a", projectID: "ws_missing", directory: "/work/x/subA")
        let b = session(id: "b", projectID: "ws_missing", directory: "/work/x/subB")
        #expect(RemoteSessionGrouping.groupKey(for: a) == "ws_missing")
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [a, b], projects: [], includeEmptyProjects: true
        )
        #expect(groups.count == 1)
        #expect(groups[0].id == "ws_missing")
        #expect(groups[0].directory == "/work/x/subA")
        #expect(groups[0].name == "subA")
        #expect(groups[0].sessions.map(\.id) == ["a", "b"])
    }

    @Test("根目录兜底组名为完整路径而非空串")
    func rootDirectoryFallbackNameIsNotEmpty() {
        let s = session(id: "s", projectID: "", directory: "/")
        #expect(RemoteSessionGrouping.groupKey(for: s) == "/")
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [s], projects: [], includeEmptyProjects: true
        )
        #expect(groups.first?.id == "/")
        #expect(groups.first?.name == "/")
    }

    @Test("置顶组在前，置顶内部保持基础顺序（已注册服务器序、兜底首次出现序）")
    func pinningOrdersPinnedFirstWithStableBaseOrder() {
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [session(id: "s", projectID: "", directory: "/f")],
            projects: [
                project(id: "p1", name: "P1", directory: "/p1"),
                project(id: "p2", name: "P2", directory: "/p2"),
            ],
            pinnedProjects: ["/f", "p2"],
            includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p2", "/f", "p1"])
    }

    @Test("项目内筛选按 groupKey 过滤，尊重 supportsUnread 门控与 attention 集合")
    func sessionFilteringScopesByGroupAndHonorsUnreadCapabilities() {
        // isUnread = idleMilliseconds > (viewedMilliseconds ?? 0)
        let sUnread = session(id: "u", projectID: "p1", directory: "/1", idle: 200, viewed: 0)
        let sAttention = session(id: "a", projectID: "p1", directory: "/1", idle: 100, viewed: 200)
        let sRead = session(id: "r", projectID: "p1", directory: "/1", idle: 100, viewed: 200)
        let sOther = session(id: "o", projectID: "p2", directory: "/2", idle: 300, viewed: 0)
        let all = [sUnread, sAttention, sRead, sOther]

        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: all).map(\.id) == ["u", "a", "r"])
        #expect(RemoteSessionGrouping.sessions(
            forGroupID: "p1", in: all, showsCatchUp: true, supportsUnread: false, attentionSessionIDs: ["a"]
        ).map(\.id) == ["u", "a", "r"])
        #expect(RemoteSessionGrouping.sessions(
            forGroupID: "p1", in: all, showsCatchUp: true, supportsUnread: true, attentionSessionIDs: ["a"]
        ).map(\.id) == ["u", "a"])

        // 模拟 sAttention 被转移到 p2：原项目不再返回它
        var moved = sAttention
        moved.projectID = "p2"
        let afterMove = [sUnread, moved, sRead, sOther]
        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: afterMove).map(\.id) == ["u", "r"])
        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: afterMove).isEmpty == false)
        #expect(RemoteSessionGrouping.sessions(forGroupID: "gone", in: afterMove).isEmpty)
    }

    @Test("归档优先于 Catch Up：两层共用 isCatchUpActive 时归档计数与列表一致")
    func archiveOverridesCatchUpAcrossBothLevels() {
        #expect(RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: true, supportsUnread: true, showsArchived: false
        ) == true)
        #expect(RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: true, supportsUnread: false, showsArchived: false
        ) == false)
        #expect(RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: false, supportsUnread: true, showsArchived: false
        ) == false)
        #expect(RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: true, supportsUnread: true, showsArchived: true
        ) == false)

        // 归档 + Catch Up 开关同时为 true：第一层归档条目数必须与第二层会话数一致
        let archived = [
            session(id: "a1", projectID: "p1", directory: "/p1", idle: 100, viewed: 200),
            session(id: "a2", projectID: "p1", directory: "/p1", idle: 300, viewed: 0),
        ]
        let projects = [project(id: "p1", name: "P1", directory: "/p1")]
        let active = RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: true, supportsUnread: true, showsArchived: true
        )
        let entries = RemoteSessionGrouping.projectEntries(
            sessions: archived, projects: projects, includeEmptyProjects: false
        )
        let levelTwo = RemoteSessionGrouping.sessions(
            forGroupID: "p1",
            in: archived,
            showsCatchUp: active,
            supportsUnread: true,
            attentionSessionIDs: []
        )
        let levelOneIDs = entries.first?.sessions.map(\.id)
        #expect(levelOneIDs == ["a1", "a2"])
        #expect(levelTwo.map(\.id) == levelOneIDs)
    }

    private func session(
        id: String,
        projectID: String,
        directory: String,
        idle: Int64? = nil,
        viewed: Int64? = nil
    ) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: projectID,
            title: id,
            directory: directory,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            idleMilliseconds: idle,
            viewedMilliseconds: viewed,
            model: nil,
            parentID: nil
        )
    }

    private func project(id: String, name: String, directory: String) -> RemoteProject {
        RemoteProject(id: id, name: name, directory: directory)
    }
}
