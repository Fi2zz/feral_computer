import Foundation
import Testing

@testable import Feral

@Suite("转移会话 API", .serialized)
struct RemoteSessionMoveClientTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    @Test("POST /api/session/{id}/move 携带目标 directory，接受 204")
    func postsMoveRequest() async throws {
        var capturedPath = ""
        var capturedMethod = ""
        var capturedBody: [String: Any] = [:]
        MockRemoteServer.respond { request in
            capturedPath = request.url?.path ?? ""
            capturedMethod = request.httpMethod ?? ""
            if let body = MockRemoteServer.body(of: request),
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedBody = json
            }
            return (204, Data())
        }

        try await client().moveSession(server: server, sessionID: "s1", directory: "/b")

        #expect(capturedMethod == "POST")
        #expect(capturedPath == "/api/session/s1/move")
        #expect(capturedBody["directory"] as? String == "/b")
    }

    @Test("服务端拒绝转移时抛出错误且不自动重试")
    func moveFailureDoesNotRetry() async throws {
        var attempts = 0
        MockRemoteServer.respond { _ in
            attempts += 1
            return (400, Data(#"{"error":{"message":"cannot move"}}"#.utf8))
        }

        await #expect(throws: RemoteError.self) {
            try await self.client().moveSession(server: self.server, sessionID: "s1", directory: "/b")
        }
        #expect(attempts == 1)
    }
}

@Suite("转移会话 Store", .serialized)
@MainActor
struct RemoteSessionMoveStoreTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
    private let projects = [
        RemoteProject(id: "p1", name: "A", directory: "/a"),
        RemoteProject(id: "p2", name: "B", directory: "/b")
    ]

    private func session(projectID: String = "p1", directory: String = "/a") -> RemoteSession {
        RemoteSession(
            id: "s1", projectID: projectID, title: "会话", directory: directory,
            updatedAt: Date(timeIntervalSince1970: 1000), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, parentID: nil
        )
    }

    private func makeStore(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [self.session()] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.projectsHandler = { _ in self.projects }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.loadProjects()
        return store
    }

    @Test("原生转移后用服务端最新 projectID 与 directory 更新分组")
    func movesWithFreshSession() async throws {
        let api = FakeRemoteAPI()
        var movedArgs: (String, String)?
        api.moveSessionHandler = { _, sessionID, directory in
            movedArgs = (sessionID, directory)
        }
        api.sessionHandler = { _, id in
            #expect(id == "s1")
            return self.session(projectID: "p2", directory: "/b")
        }
        let store = await makeStore(api)
        let target = try #require(store.projects.first { $0.id == "p2" })

        let result = await store.moveSession(try #require(store.sessions.first), to: target)

        guard case .success = result else {
            Issue.record("转移应成功")
            return
        }
        #expect(movedArgs?.0 == "s1")
        #expect(movedArgs?.1 == "/b")
        #expect(store.sessions.first?.projectID == "p2")
        #expect(store.sessions.first?.directory == "/b")
        let groups = RemoteSessionGrouping.groups(
            sessions: store.sessions, projects: store.projects, pinnedProjects: []
        )
        #expect(groups.map(\.id) == ["p2"])
        #expect(groups.first?.name == "B")
    }

    @Test("单条刷新失败时本地仍按目标项目乐观更新")
    func movesOptimisticallyWhenSessionFetchFails() async throws {
        let api = FakeRemoteAPI()
        api.moveSessionHandler = { _, _, _ in }
        api.sessionHandler = { _, _ in throw RemoteError("network down") }
        let store = await makeStore(api)
        let target = try #require(store.projects.first { $0.id == "p2" })

        let result = await store.moveSession(try #require(store.sessions.first), to: target)

        guard case .success = result else {
            Issue.record("转移应成功")
            return
        }
        #expect(store.sessions.first?.projectID == "p2")
        #expect(store.sessions.first?.directory == "/b")
    }

    @Test("move 接口失败时返回失败且不改变本地分组")
    func moveFailureKeepsOriginalGroup() async throws {
        let api = FakeRemoteAPI()
        api.moveSessionHandler = { _, _, _ in throw RemoteError("目标项目不可用") }
        api.sessionHandler = { _, _ in self.session(projectID: "p2", directory: "/b") }
        let store = await makeStore(api)
        let target = try #require(store.projects.first { $0.id == "p2" })

        let result = await store.moveSession(try #require(store.sessions.first), to: target)

        guard case .failure = result else {
            Issue.record("转移应失败")
            return
        }
        #expect(store.sessions.first?.projectID == "p1")
        #expect(store.sessions.first?.directory == "/a")
    }

    @Test("收到 session.moved 事件后同步更新 projectID")
    func sessionMovedEventSyncsProjectID() async {
        let api = FakeRemoteAPI()
        api.sessionHandler = { _, _ in self.session(projectID: "p2", directory: "/b") }
        let store = await makeStore(api)

        store.handle(.sessionMoved(sessionID: "s1", directory: "/b"))
        #expect(store.sessions.first?.directory == "/b")
        for _ in 0..<200 {
            if store.sessions.first?.projectID == "p2" { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(store.sessions.first?.projectID == "p2")
        #expect(store.sessions.first?.directory == "/b")
    }
}

@Suite("转移会话候选项目")
struct RemoteMoveSessionTargetTests {
    @Test("排除当前项目与当前目录，置顶项目优先")
    func filtersCurrentAndOrdersPinnedFirst() {
        let session = RemoteSession(
            id: "s1", projectID: "p1", title: "A", directory: "/a",
            updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
            model: nil, parentID: nil
        )
        let projects = [
            RemoteProject(id: "p1", name: "A", directory: "/a"),
            RemoteProject(id: "p2", name: "B", directory: "/b"),
            RemoteProject(id: "p3", name: "C", directory: "/c"),
            RemoteProject(id: "p4", name: "A别名", directory: "/a")
        ]

        let result = RemoteMoveSessionTargets.candidates(
            projects: projects, pinned: ["p3"], excluding: session
        )

        #expect(result.map(\.id) == ["p3", "p2"])
    }
}
