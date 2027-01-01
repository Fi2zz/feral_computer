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
