import Mantis
import SwiftUI

@main
struct FeralApp: App {
    init() {
        PreviewTempStore.cleanupAtLaunch()
        // App 界面全中文；Mantis 默认按开发区域取英文，这里显式钉到简体中文。
        chooseLanguage(Language(code: "zh-Hans"))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
