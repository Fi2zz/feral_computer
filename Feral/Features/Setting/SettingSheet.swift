import FeralSharedCore
import AlertToast
import SwiftUI

/// 设置页：按 Kimi 账号 / 语音密钥 / 电脑 / 远程存储分段展示。
struct SettingSheet: View {
    let computers: [RemoteServer]
    let computerStatuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelectComputer: (RemoteServer) -> Void
    let onRemoveComputer: (RemoteServer) -> Void
    let onAddComputer: (RemoteServer) -> Void
    let onRefreshComputers: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var pane: Pane = .account
    @State private var authEpoch = 0
    @State private var kimiAuthEpoch = 0
    @State private var isShowingPairing = false
    @State private var isShowingToast = false
    @State private var toastText = ""

    private enum Pane: String, CaseIterable, Hashable {
        case account = "账号"
        case keys = "密钥"
        case computers = "电脑"
        case storage = "存储"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("设置分类", selection: $pane) {
                        ForEach(Pane.allCases, id: \.self) { pane in
                            Text(pane.rawValue).tag(pane)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("settings.pane")
                }
                .listRowBackground(Color.clear)

                switch pane {
                case .account:
                    OpenCodeAuthSection(onSignedIn: authChanged, onSignedOut: authChanged)
                    OpenCodeUsageSection(reloadToken: authEpoch)
                    Section("Kimi Code") {
                        KimiLoginView(onChanged: {
                            onRefreshComputers()
                            kimiAuthEpoch += 1
                        })
                        NavigationLink {
                            KimiAgentsMDEditorView(onAddServer: { isShowingPairing = true })
                        } label: {
                            Label("全局指令（AGENTS.md）", systemImage: "doc.text")
                        }
                        .accessibilityIdentifier("settings.kimi.agentsMD")
                        NavigationLink {
                            KimiDeviceManagementView(
                                currentDeviceID: currentKimiDeviceID,
                                onSelectServer: { server in
                                    onSelectComputer(server)
                                    onRefreshComputers()
                                },
                                onDevicesChanged: onRefreshComputers
                            )
                        } label: {
                            Label("Kimi 电脑管理", systemImage: "desktopcomputer")
                        }
                        .accessibilityIdentifier("settings.kimi.devices")
                    }
                    KimiUsageSection(
                        reloadToken: kimiAuthEpoch,
                        computers: computers,
                        currentComputerID: currentComputerID
                    )
                case .keys:
                    DeepSeekKeySection(onError: showToast)
                case .computers:
                    RemoteComputersSettingsSection(
                        computers: computers,
                        statuses: computerStatuses,
                        currentComputerID: currentComputerID,
                        onSelect: onSelectComputer,
                        onRemove: onRemoveComputer,
                        onAdd: { isShowingPairing = true }
                    )
                case .storage:
                    StorageSettingsSection()
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .onAppear { onRefreshComputers() }
            .sheet(isPresented: $isShowingPairing) {
                RemotePairingView(onDevicesChanged: onRefreshComputers) { server in
                    onAddComputer(server)
                    isShowingPairing = false
                }
            }
            .toast(isPresenting: $isShowingToast, duration: 2) {
                AlertToast(displayMode: .alert, type: .regular, title: toastText)
            }
        }
    }

    private var currentKimiDeviceID: String? {
        guard let currentComputerID else { return nil }
        let stored = (try? RemoteServerStore().load()) ?? []
        return KimiDeviceAdminPolicy.resolvedCurrentDeviceID(
            currentComputerID: currentComputerID, primary: stored, fallback: computers
        )
    }

    private func authChanged() {
        authEpoch += 1
    }

    private func showToast(_ message: String) {
        toastText = message
        isShowingToast = true
    }
}
