import FeralSharedCore
import SwiftUI

/// 文件浏览 sheet 的目标项目。
struct RemoteProjectFilesTarget: Identifiable {
    let id: String
    let directory: String
}

/// 列表底部「新会话 / 新建项目」共用的胶囊按钮 label。
struct RemoteCreateCapsuleLabel: View {
    let title: String
    let systemImage: String
    var isLoading = false

    var body: some View {
        HStack(spacing: 6) {
            if isLoading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: systemImage)
            }
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .contentShape(Capsule())
        .glassSurface(in: Capsule(), interactive: true)
    }
}

/// 电脑会话的第一层列表：按项目归类，点击进入第二层项目内会话列表。
struct RemoteProjectListView: View {
    let store: RemoteMonitorStore
    @Binding var showsCatchUp: Bool
    let onOpenProject: (RemoteProjectRoute) -> Void
    let onOpenSession: (RemoteSession) -> Void
    var onRepair: (() -> Void)?

    @State private var browsingFiles: RemoteProjectFilesTarget?
    @State private var isShowingProjectPanel = false
    @State private var isShowingCreateProject = false
    @State private var toast = ChatToastModel()

    init(
        store: RemoteMonitorStore,
        showsCatchUp: Binding<Bool>,
        onOpenProject: @escaping (RemoteProjectRoute) -> Void,
        onOpenSession: @escaping (RemoteSession) -> Void,
        onRepair: (() -> Void)? = nil
    ) {
        self.store = store
        _showsCatchUp = showsCatchUp
        self.onOpenProject = onOpenProject
        self.onOpenSession = onOpenSession
        self.onRepair = onRepair
    }

    /// 第一层 connected 任务：先消费深链，在 await 后检查取消，未跳转时再按需兜底拉项目。
    /// 避免任务被取消（或下游吞掉 CancellationError 仍返回）后吞掉一次性深链或错压当前导航栈。
    @MainActor
    static func runRootConnectedTask(
        isConnected: () -> Bool,
        projectsAreEmpty: () -> Bool,
        consumeDeepLink: () async -> RemoteSession?,
        loadProjects: () async -> Void,
        openSession: (RemoteSession) -> Void
    ) async {
        guard isConnected(), !Task.isCancelled else { return }
        if let session = await consumeDeepLink() {
            guard !Task.isCancelled else { return }
            openSession(session)
            return
        }
        guard !Task.isCancelled, isConnected(), projectsAreEmpty() else { return }
        await loadProjects()
    }

    private var supportsUnread: Bool {
        store.capabilities.readReceipts || store.capabilities.localUnread
    }

    private var catchUpActive: Bool {
        RemoteSessionGrouping.isCatchUpActive(
            showsCatchUp: showsCatchUp,
            supportsUnread: supportsUnread,
            showsArchived: store.showsArchived
        )
    }

    private var candidateSessions: [RemoteSession] {
        store.showsArchived
            ? store.archivedSessions
            : (catchUpActive
                ? store.sessions.filter { $0.isUnread || store.attentionSessionIDs.contains($0.id) }
                : store.sessions)
    }

    private var entries: [RemoteSessionProjectGroup] {
        RemoteSessionGrouping.projectEntries(
            sessions: candidateSessions,
            projects: store.projects,
            pinnedProjects: store.pinnedProjectIDs,
            includeEmptyProjects: !store.showsArchived && !catchUpActive
        )
    }

    private var orderedProjects: [RemoteProject] {
        RemoteProjectOrdering.ordered(projects: store.projects, pinned: store.pinnedProjectIDs)
    }

    private var emptyTitle: String {
        if store.showsArchived { return "没有已归档的会话" }
        if catchUpActive { return "没有待跟进的会话" }
        return store.phase == .connected ? "这台电脑还没有项目" : "还没有加载到项目"
    }

    private var emptyDescription: String {
        if store.showsArchived { return "归档的会话会出现在这里。" }
        if catchUpActive { return "未读或需要注意的会话会出现在这里。" }
        return store.phase == .connected ? "点下方「新建项目」或「新会话」开始。" : "检查电脑连接后再试。"
    }

    var body: some View {
        List {
            if let presented = store.presentedBannerPhase {
                Section {
                    RemoteConnectionBanner(phase: presented, provider: store.server.provider, onRetry: {
                        _Concurrency.Task { await store.retry() }
                    }, onRepair: onRepair)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if entries.isEmpty {
                Section {
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: store.showsArchived ? "archivebox" : (catchUpActive ? "bell" : "folder"),
                        description: Text(emptyDescription)
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(entries) { group in
                    HStack(spacing: 4) {
                        Button {
                            open(group)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(subtitle(for: group))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                            .frame(minHeight: 52, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remote.project.\(group.id)")

                        if !group.directory.isEmpty {
                            Button {
                                browsingFiles = RemoteProjectFilesTarget(
                                    id: group.id,
                                    directory: group.directory
                                )
                            } label: {
                                Image(systemName: "folder")
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(store.phase != .connected)
                            .accessibilityLabel("浏览 \(group.name) 的文件")
                        }

                        Button {
                            store.toggleProjectPin(group.id)
                        } label: {
                            Image(systemName: store.isProjectPinned(group.id) ? "pin.fill" : "pin")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(store.isProjectPinned(group.id) ? Color.orange : Color.secondary)
                        .accessibilityLabel(store.isProjectPinned(group.id) ? "取消置顶 \(group.name)" : "置顶 \(group.name)")
                    }
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 8))
                    .contextMenu {
                        Button {
                            store.toggleProjectPin(group.id)
                        } label: {
                            Label(
                                store.isProjectPinned(group.id) ? "取消置顶" : "置顶",
                                systemImage: store.isProjectPinned(group.id) ? "pin.slash" : "pin"
                            )
                        }
                        if !group.directory.isEmpty {
                            Button {
                                browsingFiles = RemoteProjectFilesTarget(
                                    id: group.id,
                                    directory: group.directory
                                )
                            } label: {
                                Label("浏览文件", systemImage: "folder")
                            }
                            .disabled(store.phase != .connected)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .background(FeralTheme.chatBackground)
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: ChatTopBarMetrics.height)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomCreateBar
        }
        .refreshable { await store.refresh() }
        .task(id: store.phase) {
            await RemoteProjectListView.runRootConnectedTask(
                isConnected: { store.phase == .connected },
                projectsAreEmpty: { store.projects.isEmpty },
                consumeDeepLink: { await store.consumePendingDeepLinkIfNeeded() },
                loadProjects: { await store.loadProjects() },
                openSession: onOpenSession
            )
        }
        .sheet(item: $browsingFiles) { target in
            NavigationStack {
                RemoteFileTreeView(
                    store: store, directory: target.directory, mode: .browse
                )
                .presentationDragIndicator(.visible)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton {
                            browsingFiles = nil
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingCreateProject) {
            NavigationStack {
                RemoteProjectCreateForm(store: store) { created in
                    isShowingCreateProject = false
                    _Concurrency.Task { await store.loadProjects() }
                    onOpenSession(created)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { isShowingCreateProject = false }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: store.sessionActionError) { _, error in
            if let error { toast.show(error) }
        }
        .chatToast(toast)
    }

    private var bottomCreateBar: some View {
        HStack(spacing: 12) {
            Button {
                isShowingProjectPanel = true
            } label: {
                RemoteCreateCapsuleLabel(title: "新会话", systemImage: "square.and.pencil")
            }
            .disabled(store.phase != .connected)
            .accessibilityLabel("新会话")
            .accessibilityIdentifier("remote.listNewSession")
            .popover(isPresented: $isShowingProjectPanel) {
                RemoteProjectPickerPanel(
                    store: store,
                    projects: orderedProjects,
                    isPresented: $isShowingProjectPanel,
                    onSessionCreated: { created in
                        _Concurrency.Task { await store.loadProjects() }
                        onOpenSession(created)
                    }
                )
                .presentationCompactAdaptation(.popover)
            }

            Button {
                isShowingCreateProject = true
            } label: {
                RemoteCreateCapsuleLabel(title: "新建项目", systemImage: "folder.badge.plus")
            }
            .disabled(store.phase != .connected)
            .accessibilityLabel("新建项目")
            .accessibilityIdentifier("remote.listNewProject")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func open(_ group: RemoteSessionProjectGroup) {
        onOpenProject(RemoteProjectRoute(id: group.id, name: group.name, directory: group.directory))
    }

    private func subtitle(for group: RemoteSessionProjectGroup) -> String {
        var text = "\(group.sessions.count) 个会话"
        if !store.showsArchived {
            if supportsUnread {
                let unread = group.sessions.filter(\.isUnread).count
                if unread > 0 {
                    text += " · \(unread) 未读"
                }
            }
            let running = group.sessions.filter { store.activeSessionIDs.contains($0.id) }.count
            if running > 0 {
                text += " · \(running) 运行中"
            }
        }
        return text
    }
}
