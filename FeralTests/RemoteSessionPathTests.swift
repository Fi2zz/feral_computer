import Foundation
import Testing

@testable import Feral

@Suite("远程会话路径替换")
struct RemoteSessionPathTests {
    @Test("把路径里的当前会话原地替换成新会话")
    func replacesCurrent() {
        let old = session("old")
        let current = session("current")
        let created = session("new")
        let path: [ComputerRoute] = [.session(old), .session(current)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "current", with: created
        )

        #expect(updated == [.session(old), .session(created)])
    }

    @Test("路径里找不到当前会话时追加新会话")
    func appendsWhenMissing() {
        let old = session("old")
        let created = session("new")
        let path: [ComputerRoute] = [.session(old)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: created
        )

        #expect(updated == [.session(old), .session(created)])
    }

    @Test("混合路由里只把匹配的最后一个会话路由原位替换，不动项目路由")
    func replacesOnlyMatchingSessionRouteInMixedPath() {
        let route = RemoteProjectRoute(id: "p1", name: "P1", directory: "/p1")
        let first = session("a")
        let current = session("c")
        let created = session("n")
        let path: [ComputerRoute] = [.project(route), .session(first), .session(current)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "c", with: created
        )

        #expect(updated == [.project(route), .session(first), .session(created)])
    }

    @Test("混合路由找不到目标会话时追加到末尾并保留项目路由")
    func appendsSessionRouteWhenCurrentMissingInMixedPath() {
        let route = RemoteProjectRoute(id: "p1", name: "P1", directory: "/p1")
        let created = session("n")
        let path: [ComputerRoute] = [.project(route)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: created
        )

        #expect(updated == [.project(route), .session(created)])
    }

    @Test("项目标题优先取 store.projects 最新名，找不到项目回退路由名")
    func resolvedNamePrefersLatestProjectNameAndFallsBack() {
        let route = RemoteProjectRoute(id: "p1", name: "旧名", directory: "/p1")
        #expect(route.resolvedName(in: [
            RemoteProject(id: "p1", name: "新名", directory: "/p1")
        ]) == "新名")
        #expect(route.resolvedName(in: []) == "旧名")
    }

    private func session(_ id: String) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: "p1",
            title: id,
            directory: "/work/p1",
            updatedAt: .init(),
            idleMilliseconds: nil,
            viewedMilliseconds: nil,
            model: nil,
            parentID: nil
        )
    }
}
