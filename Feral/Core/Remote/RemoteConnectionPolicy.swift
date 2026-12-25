import Foundation

/// 远程连接只在 App 前台时建立。
enum RemoteConnectionPolicy {
    static func isVisible(sceneActive: Bool) -> Bool {
        sceneActive
    }
}
