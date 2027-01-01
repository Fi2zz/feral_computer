import FeralSharedCore
import KimiKit
import SwiftUI

/// 指定项目（或兜底项目组）下的会话列表：平铺会话行，含新建、归档筛选和行操作。
struct RemoteSessionListView: View {
    let store: RemoteMonitorStore
    let project: RemoteProjectRoute
    @Binding var showsCatchUp: Bool
    let onOpenSession: (RemoteSession) -> Void
    var onRepair: (() -> Void)?

    @State private var creatingSession = false
    @State private var browsingFiles: RemoteProjectFilesTarget?
    @State private var renaming: RemoteSession?
    @State private var renameText = ""
    @State private var movingSession: RemoteSession?
    @State private var deleting: RemoteSession?
    @State private var share: RemoteSharePayload?
    @State private var toast = ChatToastModel()
    @State private var worktreeDeletion: WorktreeDeletionTarget?

    init(
        store: RemoteMonitorStore,
        project: RemoteProjectRoute,
        showsCatchUp: Binding<Bool>,
        onOpenSession: @escaping (RemoteSession) -> Void,
        onRepair: (() -> Void)? = nil
    ) {
        self.store = store
        self.project = project
        self._showsCatchUp = showsCatchUp
        self.onOpenSession = onOpenSession
        self.onRepair = onRepair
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

    private var projectSessions: [RemoteSession] {
        RemoteSessionGrouping.sessions(
            forGroupID: project.id,
            in: store.showsArchived ? store.archivedSessions : store.sessions,
            showsCatchUp: catchUpActive,
            supportsUnread: supportsUnread,
            attentionSessionIDs: store.attentionSessionIDs
        )
    }

    private var resolvedName: String {
        project.resolvedName(in: store.projects)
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
            if projectSessions.isEmpty {
                Section {
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: store.showsArchived
                            ? "archivebox"
                            : (catchUpActive ? "bell" : "bubble.left.and.bubble.right"),
                        description: Text(emptyDescription)
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(projectSessions) { session in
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
        }
        .listStyle(.plain)
        // plain 样式下系统仍会在 section 之间留出明显的空白，归零才够紧凑。
        .listSectionSpacing(0)
        .navigationTitle(resolvedName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !project.directory.isEmpty {
                    Button {
                        browsingFiles = RemoteProjectFilesTarget(
                            id: project.id, directory: project.directory
                        )
                    } label: {
                        Image(systemName: "folder")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityLabel("浏览 \(resolvedName) 的文件")
                }

                Menu {
                    if supportsUnread && !store.showsArchived {
                        Button {
                            showsCatchUp.toggle()
                        } label: {
                            Label("Catch Up", systemImage: showsCatchUp ? "bell.fill" : "bell")
                        }
                    }
                    Button(store.showsArchived ? "显示进行中" : "显示归档") {
                        _Concurrency.Task { await store.setShowsArchived(!store.showsArchived) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("remote.projectSessions.more")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomCreateBar
        }
        .scrollContentBackground(.hidden)
        .background(FeralTheme.chatBackground)
        .refreshable { await store.refresh() }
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
        Button {
            createSession()
        } label: {
            RemoteCreateCapsuleLabel(
                title: "新会话",
                systemImage: "square.and.pencil",
                isLoading: creatingSession
            )
        }
        .buttonStyle(.plain)
        .disabled(store.phase != .connected || project.directory.isEmpty || creatingSession)
        .accessibilityLabel("新会话")
        .accessibilityIdentifier("remote.projectNewSession")
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func createSession() {
        guard !creatingSession, store.phase == .connected, !project.directory.isEmpty else { return }
        creatingSession = true
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingSession = false
                if let created {
                    onOpenSession(created)
                } else {
                    // 同样的错误第二次出现时 onChange 不会再触发，这里主动提示。
                    toast.show(store.sessionActionError ?? "操作失败")
                }
            }
        }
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

    private var emptyTitle: String {
        if store.showsArchived { return "该项目没有已归档的会话" }
        if catchUpActive { return "该项目没有待跟进的会话" }
        return store.phase == .connected ? "这个项目还没有会话" : "还没有加载到会话"
    }

    private var emptyDescription: String {
        if store.showsArchived { return "归档的会话会出现在这里。" }
        if catchUpActive { return "未读或需要注意的会话会出现在这里。" }
        return store.phase == .connected
            ? "点下方「新会话」开始。"
            : "检查电脑上的 OpenCode 是否还在运行。"
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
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
