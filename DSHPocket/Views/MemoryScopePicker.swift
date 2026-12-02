import SwiftUI
import DSHKit

/// 作用域的两级选择：全局 / 工作区 / 指定会话。
///
/// 第二级只在选了「工作区」或「指定会话」时出现，按最近活跃降序；
/// 编辑旧条目时把它自己所属的项目/会话补进列表，避免“列表里没有就丢作用域”。
struct MemoryScopePicker: View {
    @Binding var choice: MemoryScopeChoice
    let projects: [WorkspaceSummary]
    let sessions: [PocketSession]

    private enum ScopeKind: Hashable {
        case global
        case workspace
        case session
    }

    var body: some View {
        Picker(L10n.t("作用域"), selection: kindBinding) {
            Text(L10n.t("全局记忆")).tag(ScopeKind.global)
            Text(L10n.t("工作区")).tag(ScopeKind.workspace)
            Text(L10n.t("指定会话")).tag(ScopeKind.session)
        }
        if kind == .workspace {
            if sortedProjects.isEmpty {
                Text(L10n.t("还没有工作区")).foregroundStyle(.secondary)
            } else {
                Picker(L10n.t("选择工作区"), selection: projectBinding) {
                    ForEach(sortedProjects, id: \.path) { project in
                        Text(project.title).tag(project.path)
                    }
                }
            }
        }
        if kind == .session {
            if sortedSessions.isEmpty {
                Text(L10n.t("还没有会话")).foregroundStyle(.secondary)
            } else {
                Picker(L10n.t("选择会话"), selection: sessionBinding) {
                    ForEach(sortedSessions, id: \.sessionId) { session in
                        Text(session.displayTitle).tag(session.sessionId)
                    }
                }
            }
        }
    }

    private var kind: ScopeKind {
        switch choice {
        case .global: return .global
        case .project: return .workspace
        case .session: return .session
        }
    }

    /// 一级选择；切到后两者时默认选最近活跃的一个。
    private var kindBinding: Binding<ScopeKind> {
        Binding(get: { kind }, set: { newKind in
            switch newKind {
            case .global:
                choice = .global
            case .workspace:
                choice = sortedProjects.first.map { .project($0.path) } ?? .project("")
            case .session:
                choice = sortedSessions.first.map { .session($0.sessionId) } ?? .session("")
            }
        })
    }

    /// 工作区按最近活跃降序；编辑旧条目时把它自己补进来。
    private var sortedProjects: [WorkspaceSummary] {
        var list = projects.sorted { ($0.lastActiveAt ?? 0) > ($1.lastActiveAt ?? 0) }
        if case .project(let path) = choice, !path.isEmpty,
           !list.contains(where: { $0.path == path }) {
            list.append(WorkspaceSummary(
                workspaceId: path, path: path,
                title: URL(fileURLWithPath: path).lastPathComponent,
                sessionCount: 0
            ))
        }
        return list
    }

    /// 会话按最近活跃降序；编辑旧条目时把它自己补进来。
    private var sortedSessions: [PocketSession] {
        var list = sessions.sorted { $0.updatedAt > $1.updatedAt }
        if case .session(let id) = choice, !id.isEmpty,
           !list.contains(where: { $0.sessionId == id }) {
            list.append(PocketSession(
                sessionId: id, updatedAt: 0, running: false, blank: false,
                title: "\(L10n.t("会话")) \(id.prefix(8))"
            ))
        }
        return list
    }

    private var projectBinding: Binding<String> {
        Binding(
            get: { choice.projectPath ?? sortedProjects.first?.path ?? "" },
            set: { choice = .project($0) }
        )
    }

    private var sessionBinding: Binding<String> {
        Binding(
            get: { choice.sessionId ?? sortedSessions.first?.sessionId ?? "" },
            set: { choice = .session($0) }
        )
    }
}
