import Testing

@testable import Feral

@Suite("远程连接时机")
struct RemoteConnectionPolicyTests {
    @Test("App 在前台即连接")
    func foregroundConnects() {
        #expect(RemoteConnectionPolicy.isVisible(sceneActive: true))
    }

    @Test("App 进后台挂起连接")
    func backgroundSuspends() {
        #expect(!RemoteConnectionPolicy.isVisible(sceneActive: false))
    }
}
