import FeralSharedCore
import SwiftUI

/// 「转移到项目」候选目标：排除当前归属后按项目置顶优先排序。
nonisolated enum RemoteMoveSessionTargets {
    static func candidates(
        projects: [RemoteProject], pinned: Set<String>, excluding session: RemoteSession
    ) -> [RemoteProject] {
        RemoteProjectOrdering.ordered(projects: projects, pinned: pinned).filter { project in
            project.id != session.projectID && project.directory != session.directory
        }
    }
}

/// 选择目标项目并把当前会话原地转移过去（OpenCode 原生 /move）。
struct RemoteMoveSessionSheet: View {
    let store: RemoteMonitorStore
    let session: RemoteSession
    let onMoved: (RemoteProject) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isRefreshing = true
    @State private var movingProjectID: String?
    @State private var errorMessage: String?

    private var targetProjects: [RemoteProject] {
        RemoteMoveSessionTargets.candidates(
            projects: store.projects,
            pinned: store.pinnedProjectIDs,
            excluding: session
        )
    }

    private var moveEnabled: Bool {
        movingProjectID == nil && store.phase == .connected
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if targetProjects.isEmpty {
                        Text(isRefreshing ? "加载项目中…" : "暂无可转移的目标项目")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(targetProjects) { project in
                            projectRow(project)
                        }
                    }
                } header: {
                    Text("把「\(session.displayTitle)」转移到")
                }
            }
            .navigationTitle("转移到项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .task { await refresh() }
        .alert("转移失败", isPresented: errorPresented) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func projectRow(_ project: RemoteProject) -> some View {
        Button {
            move(to: project)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.displayName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(project.directory)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if movingProjectID == project.id {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!moveEnabled)
        .accessibilityIdentifier("remote.moveSessionTarget.\(project.id)")
    }

    private func refresh() async {
        await RemoteProjectPickerRefresh.run(
            connected: store.phase == .connected,
            load: { await store.loadProjects() },
            setRefreshing: { isRefreshing = $0 }
        )
    }

    private func move(to project: RemoteProject) {
        guard moveEnabled else { return }
        movingProjectID = project.id
        _Concurrency.Task { @MainActor in
            let result = await store.moveSession(session, to: project)
            movingProjectID = nil
            switch result {
            case .success:
                dismiss()
                onMoved(project)
            case .failure(let error):
                guard !(error is CancellationError) else { return }
                errorMessage = (error as? RemoteError)?.message ?? error.localizedDescription
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }
}
