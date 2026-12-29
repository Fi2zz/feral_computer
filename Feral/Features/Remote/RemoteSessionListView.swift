import FeralSharedCore
import KimiKit
import SwiftUI

/// 电脑上的根 session 列表，含新建、归档筛选和行操作。
struct RemoteSessionListView: View {
    let store: RemoteMonitorStore
    let onOpenSession: (RemoteSession) -> Void
    var onRepair: (() -> Void)? = nil
    @Binding var showsCatchUp: Bool

    @State private var creatingProjectID: String?
    @State private var browsingFiles: ProjectFiles?
    @State private var renaming: RemoteSession?
    @State private var renameText = ""
    @State private var movingSession: RemoteSession?
    @State private var deleting: RemoteSession?
    @State private var share: RemoteSharePayload?
    @State private var toast = ChatToastModel()
    @State private var collapsedProjects: Set<String> = []
    @State private var listTopInset: CGFloat = 0
    @State private var worktreeDeletion: WorktreeDeletionTarget?
    @State private var isShowingProjectPanel = false
    @State private var isShowingCreateProject = false

    private var supportsUnread: Bool {
        store.capabilities.readReceipts || store.capabilities.localUnread
    }

    private var visibleSessions: [RemoteSession] {
        var base = store.showsArchived ? store.archivedSessions : store.sessions
        if showsCatchUp && supportsUnread {
            base = base.filter { $0.isUnread || store.attentionSessionIDs.contains($0.id) }
        }
        return base
    }

    private var projectGroups: [RemoteSessionProjectGroup] {
        RemoteSessionGrouping.groups(
            sessions: visibleSessions,
            projects: store.projects,
            pinnedProjects: store.pinnedProjectIDs
        )
    }

    private var orderedProjects: [RemoteProject] {
        RemoteProjectOrdering.ordered(
            projects: store.projects,
            pinned: store.pinnedProjectIDs
        )
    }

    private func toggle(_ id: String) {
        if collapsedProjects.contains(id) {
            collapsedProjects.remove(id)
        } else {
            collapsedProjects.insert(id)
        }
    }

    private func create(in group: RemoteSessionProjectGroup) {
        guard creatingProjectID == nil,
              store.phase == .connected,
              !group.directory.isEmpty
        else { return }
        creatingProjectID = group.id
        _Concurrency.Task {
            let created = await store.createSession(directory: group.directory)
            await MainActor.run {
                creatingProjectID = nil
                if let created {
                    onOpenSession(created)
                } else {
                    // 同样的错误第二次出现时 onChange 不会再触发，这里主动提示。
                    toast.show(store.sessionActionError ?? "操作失败")
                }
            }
        }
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
            if visibleSessions.isEmpty {
                Section {
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: "desktopcomputer",
                        description: Text(emptyDescription)
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(projectGroups) { group in
                    Section {
                        if !collapsedProjects.contains(group.id) {
                            ForEach(group.sessions) { session in
                                Button {
                                    onOpenSession(session)
                                } label: {
                                    RemoteSessionRow(
                                        session: session,
                                        isWorking: !store.showsArchived
                                            && store.activeSessionIDs.contains(session.id),
                                        hasAttention: !store.showsArchived
                                            && store.attentionSessionIDs.contains(session.id),
                                        isPinned: store.isPinned(session.id),
                                        isMuted: store.isMuted(session.id),
                                        showsUnread: supportsUnread
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu { menu(for: session) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        requestDelete(session)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    } header: {
                        PinnedAwareHeader(topInset: listTopInset) { isPinned in
                            VStack(spacing: 0) {
                                HStack(spacing: 10) {
                                    HStack(spacing: 6) {
                                        Image(systemName: collapsedProjects.contains(group.id)
                                              ? "chevron.right"
                                              : "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                        Text(group.name)
                                            .font(.headline)
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            toggle(group.id)
                                        }
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityLabel(
                                        collapsedProjects.contains(group.id)
                                            ? "展开 \(group.name)"
                                            : "折叠 \(group.name)"
                                    )

                                    if !store.showsArchived && !group.directory.isEmpty {
                                        Button {
                                            browsingFiles = ProjectFiles(
                                                id: group.id, directory: group.directory
                                            )
                                        } label: {
                                            Image(systemName: "folder")
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(store.phase != .connected)
                                        .accessibilityLabel("浏览 \(group.name) 的文件")

                                        Button {
                                            create(in: group)
                                        } label: {
                                            Group {
                                                if creatingProjectID == group.id {
                                                    ProgressView().controlSize(.small)
                                                } else {
                                                    Image(systemName: "plus")
                                                }
                                            }
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(store.phase != .connected || creatingProjectID != nil)
                                        .accessibilityLabel("在 \(group.name) 新建会话")
                                    }

                                    Button {
                                        store.toggleProjectPin(group.id)
                                    } label: {
                                        Image(systemName: store.isProjectPinned(group.id) ? "pin.fill" : "pin")
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(
                                        store.isProjectPinned(group.id)
                                            ? "取消置顶 \(group.name)"
                                            : "置顶 \(group.name)"
                                    )
                                }

                                // 与列表行的分隔线一致；吸顶时系统会自己画一条，不再重复。
                                Rectangle()
                                    .fill(FeralTheme.listSeparator)
                                    .frame(height: 1)
                                    .opacity(isPinned ? 0 : 1)
                            }
                            .textCase(nil)
                            // 系统默认还会给 header 上下各留约 10pt，压成 0 才足够紧凑。
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        // plain 样式下系统仍会在 section 之间留出明显的空白，归零才够紧凑。
        .listSectionSpacing(0)
        .coordinateSpace(name: "remoteSessionList")
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentInsets.top
        } action: { _, inset in
            listTopInset = inset
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: ChatTopBarMetrics.height)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomCreateBar
        }
        .scrollContentBackground(.hidden)
        .background(FeralTheme.chatBackground)
        .refreshable { await store.refresh() }
        .task(id: store.phase) {
            guard store.phase == .connected else { return }
            if let session = await store.consumePendingDeepLinkIfNeeded() {
                onOpenSession(session)
            }
        }
        .sheet(item: $worktreeDeletion) { target in
            WorktreeDeleteConfirmSheet(
                target: target,
                onDelete: { deleteBranch in
                    worktreeDeletion = nil
                    _Concurrency.Task {
                        let outcome = await store.deleteSessionWithWorktree(
                            target.session, removeWorktree: true, deleteBranch: deleteBranch
                        )
                        await MainActor.run {
                            if outcome == "failed" {
                                toast.show("会话已删除，但工作树目录已保留")
                            } else if let error = store.sessionActionError {
                                toast.show(error)
                            }
                        }
                    }
                },
                onKeep: {
                    worktreeDeletion = nil
                    _Concurrency.Task {
                        _ = await store.deleteSessionWithWorktree(
                            target.session, removeWorktree: false, deleteBranch: false
                        )
                        await MainActor.run {
                            if let error = store.sessionActionError {
                                toast.show(error)
                            }
                        }
                    }
                }
            )
        }
        .sheet(item: $movingSession) { session in
            RemoteMoveSessionSheet(store: store, session: session) { project in
                toast.show("已转移到「\(project.displayName)」")
            }
        }
        .sheet(item: $share) { payload in
            if let text = payload.text {
                RemoteShareSheet(items: [text])
            } else if let url = payload.fileURL {
                RemoteShareSheet(items: [url])
            }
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
        .alert("重命名会话", isPresented: renamePresented) {
            TextField("标题", text: $renameText)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                guard let session = renaming else { return }
                let title = renameText
                renaming = nil
                _Concurrency.Task { await store.renameSession(session, title: title) }
            }
        }
        .confirmationDialog(
            "删除这个会话？",
            isPresented: deletePresented,
            presenting: deleting
        ) { session in
            Button("删除", role: .destructive) {
                deleting = nil
                _Concurrency.Task { await store.deleteSession(session) }
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("会话及其内容会从电脑上永久删除。")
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
                createButtonLabel(title: "新会话", systemImage: "square.and.pencil")
            }
            .disabled(store.phase != .connected)
            .accessibilityLabel("新会话")
            .accessibilityIdentifier("remote.listNewSession")
            .popover(isPresented: $isShowingProjectPanel) {
                RemoteProjectPickerPanel(
                    store: store,
                    projects: orderedProjects,
                    isPresented: $isShowingProjectPanel,
                    onSessionCreated: { onOpenSession($0) }
                )
                .presentationCompactAdaptation(.popover)
            }

            Button {
                isShowingCreateProject = true
            } label: {
                createButtonLabel(title: "新建项目", systemImage: "folder.badge.plus")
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

    private func createButtonLabel(title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .contentShape(Capsule())
        .glassSurface(in: Capsule(), interactive: true)
    }

    @ViewBuilder
    private func menu(for session: RemoteSession) -> some View {
        Button {
            store.togglePin(session.id)
        } label: {
            Label(store.isPinned(session.id) ? "取消置顶" : "置顶",
                  systemImage: store.isPinned(session.id) ? "pin.slash" : "pin")
        }

        Button {
            store.toggleMute(session.id)
        } label: {
            Label(store.isMuted(session.id) ? "取消静音" : "静音",
                  systemImage: store.isMuted(session.id) ? "bell.slash.fill" : "bell.slash")
        }

        if store.capabilities.localUnread {
            if session.isUnread {
                Button {
                    _Concurrency.Task { await store.markSessionViewed(session) }
                } label: {
                    Label("标为已读", systemImage: "envelope.open")
                }
            } else {
                Button {
                    _Concurrency.Task { await store.markSessionUnread(session.id) }
                } label: {
                    Label("标为未读", systemImage: "envelope.badge")
                }
            }
        }

        Button {
            renaming = session
            renameText = session.displayTitle
        } label: {
            Label("重命名", systemImage: "pencil")
        }

        Button {
            _Concurrency.Task {
                await store.archiveSession(session, archived: !store.showsArchived)
            }
        } label: {
            Label(store.showsArchived ? "取消归档" : "归档",
                  systemImage: store.showsArchived ? "tray.and.arrow.up" : "archivebox")
        }

        if store.server.provider == .opencode {
            Button {
                movingSession = session
            } label: {
                Label("转移到项目…", systemImage: "arrow.right.to.line")
            }
            .disabled(store.activeSessionIDs.contains(session.id))
            .accessibilityIdentifier("remote.moveSessionAction")
        }

        Button {
            _Concurrency.Task { _ = await store.forkSession(session) }
        } label: {
            Label("Fork", systemImage: "arrow.triangle.branch")
        }

        Button {
            _Concurrency.Task {
                let markdown = await store.shareMarkdown(for: session)
                share = RemoteSharePayload(text: markdown)
            }
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }

        if store.server.provider == .kimiCode {
            Button {
                _Concurrency.Task {
                    let markdown = await store.shareMarkdown(for: session)
                    do {
                        let url = try RemoteKimiExport.writeMarkdownExport(
                            markdown,
                            title: session.displayTitle,
                            sessionID: session.id
                        )
                        share = RemoteSharePayload(fileURL: url)
                    } catch {
                        toast.show("导出失败：\(error.localizedDescription)")
                    }
                }
            } label: {
                Label("导出", systemImage: "arrow.down.doc")
            }

            Button {
                _Concurrency.Task {
                    guard let data = await store.exportDiagnosticZip(session) else { return }
                    do {
                        let url = try RemoteKimiExport.writeDiagnosticZip(
                            data,
                            title: session.displayTitle,
                            sessionID: session.id
                        )
                        share = RemoteSharePayload(fileURL: url)
                    } catch {
                        toast.show("导出诊断包失败：\(error.localizedDescription)")
                    }
                }
            } label: {
                Label("导出诊断包 (.zip，含日志)", systemImage: "archivebox")
            }
        } else {
            Button {
                _Concurrency.Task {
                    guard let data = await store.exportSession(session) else { return }
                    let first = data.first { ![9, 10, 13, 32].contains($0) }
                    let ext = (first == 0x7B || first == 0x5B) ? "json" : "md"
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("\(session.id).\(ext)")
                    try? data.write(to: url)
                    share = RemoteSharePayload(fileURL: url)
                }
            } label: {
                Label("导出", systemImage: "arrow.down.doc")
            }
        }

        if store.server.provider == .kimiCode {
            Button {
                _Concurrency.Task { _ = await store.generateSessionTitle(sessionID: session.id) }
            } label: {
                Label("智能生成标题", systemImage: "wand.and.stars")
            }
        }

        Button(role: .destructive) {
            requestDelete(session)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func requestDelete(_ session: RemoteSession) {
        guard store.server.provider == .kimiCode,
              let path = session.worktreeDetail?.path ?? session.worktreePath,
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            deleting = session
            return
        }
        let sessionID = session.id
        _Concurrency.Task {
            let inspections = await store.inspectWorktrees(paths: [path])
            await MainActor.run {
                guard store.sessions.contains(where: { $0.id == sessionID })
                    || store.archivedSessions.contains(where: { $0.id == sessionID })
                else {
                    if let error = store.sessionActionError { toast.show(error) }
                    return
                }
                if let inspection = inspections?.first(where: { $0.path == path }) {
                    worktreeDeletion = WorktreeDeletionTarget(
                        session: session, inspection: inspection, path: path
                    )
                } else if let error = store.sessionActionError {
                    toast.show(error)
                } else if inspections != nil {
                    worktreeDeletion = WorktreeDeletionTarget(
                        session: session,
                        inspection: KimiWorktreeInspection(
                            path: path, uncommittedFiles: 0, unpushedCommits: 0, sessions: []
                        ),
                        path: path
                    )
                } else {
                    toast.show("无法检查工作树状态，请稍后重试")
                }
            }
        }
    }

    private var isProblem: Bool {
        store.presentedBannerPhase != nil
    }

    private var emptyTitle: String {
        if store.showsArchived { return "没有已归档的会话" }
        return store.phase == .connected ? "这台电脑还没有会话" : "还没有加载到会话"
    }

    private var emptyDescription: String {
        if store.showsArchived {
            return "归档的会话会出现在这里。"
        }
        return store.phase == .connected
            ? "在电脑上开一个会话。"
            : "检查电脑上的 OpenCode 是否还在运行。"
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private struct ProjectFiles: Identifiable {
        let id: String
        let directory: String
    }
}

/// 项目 header：吸顶浮动时系统会在 header 下方自己画一条分隔线，自补的那条要藏起来。
private struct PinnedAwareHeader<Content: View>: View {
    let topInset: CGFloat
    let content: (_ isPinned: Bool) -> Content

    @State private var isPinned = false

    init(topInset: CGFloat, @ViewBuilder content: @escaping (_ isPinned: Bool) -> Content) {
        self.topInset = topInset
        self.content = content
    }

    var body: some View {
        content(isPinned)
            .background {
                GeometryReader { proxy in
                    let minY = proxy.frame(in: .named("remoteSessionList")).minY
                    Color.clear
                        .onChange(of: minY, initial: true) { _, value in
                            // 吸顶位置比 header 自然位置低约 10pt，取中间值判断。
                            isPinned = value <= topInset + 16
                        }
                }
            }
    }
}

struct RemoteSessionRow: View {
    let session: RemoteSession
    let isWorking: Bool
    let hasAttention: Bool
    var isPinned = false
    var isMuted = false
    var showsUnread = true
    /// 是否在标题下方显示项目目录名。
    var showsProjectName = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 3) {
                Text(session.displayTitle)
                    .font(.body)
                    .lineLimit(1)
                    .foregroundStyle(showsUnread && session.isUnread ? .primary : .secondary)
                if showsProjectName {
                    Text(projectName)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(DateFormat.shortDateTimeText(session.updatedAt))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if isMuted {
                Image(systemName: "bell.slash.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if isWorking {
                ProgressView().controlSize(.small)
            } else if showsUnread && session.isUnread {
                Circle().fill(.blue).frame(width: 6, height: 6)
            }
        }
        .padding(.vertical, 2)
    }

    private var indicatorColor: Color {
        isWorking || hasAttention
            ? .orange
            : (showsUnread && session.isUnread ? .blue : .secondary.opacity(0.35))
    }

    private var projectName: String {
        let name = (session.directory as NSString).lastPathComponent
        return name.isEmpty ? session.directory : name
    }
}
