import Observation
import SwiftUI
import Testing
import UIKit

@testable import Feral

@Suite("远程页面导航生命周期", .serialized)
@MainActor
struct RemoteNavigationLifecycleTests {
    private let server = RemoteServer(
        name: "Mac",
        url: "http://192.168.1.2:4096",
        token: "tok"
    )

    private let session = RemoteSession(
        id: "s1",
        projectID: "p",
        title: "A",
        directory: "/a",
        updatedAt: .init(),
        idleMilliseconds: nil,
        viewedMilliseconds: nil,
        model: nil,
        parentID: nil
    )

    @Test("跨项目页与会话页多层往返不会重新连接电脑")
    func navigatingProjectAndSessionLevelsDoesNotReconnect() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [session] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        let box = PathBox()
        let window = testWindow()
        let controller = UIHostingController(
            rootView: HarnessView(store: store, box: box)
        )
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }

        await settle()
        #expect(store.phase == .connected)
        let connections = api.infoCalls.count

        let route = RemoteProjectRoute(id: "p", name: "A", directory: "/a")
        box.path = [.project(route)]
        await settle()
        #expect(api.messagesCalls.isEmpty)
        #expect(api.infoCalls.count == connections)

        box.path = [.project(route), .session(session)]
        for _ in 0..<200 where api.messagesCalls.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(api.messagesCalls == ["s1"])
        #expect(api.infoCalls.count == connections)

        box.path = [.project(route)]
        await settle()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)

        box.path = []
        await settle()

        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)
    }

    @Test("已连接时列表页重新出现不会重新连接电脑")
    func reappearingListRootDoesNotReconnect() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [session] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.connect()
        #expect(store.phase == .connected)
        let connections = api.infoCalls.count

        let window = testWindow()
        let controller = UIHostingController(
            rootView: RemoteComputerRootView(
                store: store,
                isActive: true,
                showsCatchUp: .constant(false),
                onOpenProject: { _ in },
                onOpenSession: { _ in },
                onRepair: {},
                onAddComputer: {}
            )
        )
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }

        await settle()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)
    }

    @Test("重复激活已连接的 store 不会重新连接")
    func activatingConnectedStoreIsIdempotent() async {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [session] }
        api.activeHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }

        let store = RemoteMonitorStore(
            server: server,
            api: api,
            persistServer: { _ in },
            sleep: { _ in }
        )
        await store.activate()
        #expect(store.phase == .connected)
        let connections = api.infoCalls.count

        await store.activate()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)

        await store.setVisible(false)
        #expect(store.phase == .idle)
        await store.activate()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count > connections)
    }

    @Test("connected 任务先消费深链并在成功跳转后返回，不额外拉项目")
    func deepLinkConsumedBeforeLoadProjects() async {
        var events: [String] = []
        await RemoteProjectListView.runRootConnectedTask(
            isConnected: { true },
            projectsAreEmpty: { true },
            consumeDeepLink: {
                events.append("consume")
                return self.session
            },
            loadProjects: {
                events.append("load")
            },
            openSession: { opened in
                events.append("open:\(opened.id)")
            }
        )
        #expect(events == ["consume", "open:\(session.id)"])
    }

    @Test("深链挂起期间取消且下游忽略取消仍返回会话时，不跳转也不补拉项目")
    func cancelledDeepLinkWithLateSessionDoesNotPushOrLoad() async {
        let gate = ContinuationGate()
        let openedCount = CounterBox()
        let loadedCount = CounterBox()
        let target = session

        let task = Task { @MainActor in
            await RemoteProjectListView.runRootConnectedTask(
                isConnected: { true },
                projectsAreEmpty: { true },
                consumeDeepLink: {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        gate.resume = { continuation.resume() }
                    }
                    return target
                },
                loadProjects: {
                    loadedCount.count += 1
                },
                openSession: { _ in
                    openedCount.count += 1
                }
            )
        }

        for _ in 0..<500 where gate.resume == nil {
            await Task.yield()
        }
        #expect(gate.resume != nil)
        task.cancel()
        gate.resume?()
        await task.value

        #expect(openedCount.count == 0)
        #expect(loadedCount.count == 0)
    }

    @Test("深链挂起期间取消且返回 nil 时不补拉项目")
    func cancelledDeepLinkWithNilResultDoesNotLoadProjects() async {
        let gate = ContinuationGate()
        let loadedCount = CounterBox()

        let task = Task { @MainActor in
            await RemoteProjectListView.runRootConnectedTask(
                isConnected: { true },
                projectsAreEmpty: { true },
                consumeDeepLink: {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        gate.resume = { continuation.resume() }
                    }
                    return nil
                },
                loadProjects: {
                    loadedCount.count += 1
                },
                openSession: { _ in }
            )
        }

        for _ in 0..<500 where gate.resume == nil {
            await Task.yield()
        }
        #expect(gate.resume != nil)
        task.cancel()
        gate.resume?()
        await task.value

        #expect(loadedCount.count == 0)
    }

    @Test("无深链时仅在已连接且项目为空时兜底 loadProjects")
    func loadProjectsFallbackOnlyWhenNeeded() async {
        func run(connected: Bool, projectsEmpty: Bool) async -> (consume: Int, load: Int) {
            let consumeCount = CounterBox()
            let loadCount = CounterBox()
            await RemoteProjectListView.runRootConnectedTask(
                isConnected: { connected },
                projectsAreEmpty: { projectsEmpty },
                consumeDeepLink: {
                    consumeCount.count += 1
                    return nil
                },
                loadProjects: {
                    loadCount.count += 1
                },
                openSession: { _ in }
            )
            return (consumeCount.count, loadCount.count)
        }

        #expect(await run(connected: true, projectsEmpty: true) == (consume: 1, load: 1))
        #expect(await run(connected: true, projectsEmpty: false) == (consume: 1, load: 0))
        #expect(await run(connected: false, projectsEmpty: true) == (consume: 0, load: 0))
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// 离屏 SwiftUI 视图要挂到窗口里才会触发生命周期回调。
    private func testWindow() -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.isHidden = false
        return window
    }
}

private final class ContinuationGate: @unchecked Sendable {
    var resume: (() -> Void)?
}

private final class CounterBox: @unchecked Sendable {
    var count = 0
}

@MainActor
@Observable
private final class PathBox {
    var path: [ComputerRoute] = []
}

private struct HarnessView: View {
    let store: RemoteMonitorStore
    let box: PathBox

    var body: some View {
        let _ = box.path
        @Bindable var box = box
        ComputerRootView(
            store: store,
            isActive: true,
            showsCatchUp: .constant(false),
            path: $box.path,
            onRepair: {},
            onAddComputer: {}
        )
    }
}
