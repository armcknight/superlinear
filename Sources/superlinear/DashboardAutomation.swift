/// Something a workspace's config lets superlinear do without the owner, which
/// the dashboard shows as an icon: how its work starts, merges and goes on.
struct DashboardAutomation: Codable, Sendable, Equatable {
    /// In the order the dashboard shows them. `DashboardPage` has an icon for
    /// each.
    enum Kind: String, Codable, Sendable, CaseIterable {
        case newIssues, readyIssues, githubIssues, stacking, autoMerge
        case planning, createIssues, promoteIssues, otherChanges

        /// The stage that issues enter without the owner because of the
        /// automation, or nil for one that moves no issue through the
        /// pipeline. The dashboard shows the icon before that stage.
        var stage: Dashboard.Stage? {
            switch self {
            case .newIssues, .readyIssues, .githubIssues, .stacking, .promoteIssues: .queued
            case .autoMerge: .done
            case .planning, .createIssues, .otherChanges: nil
            }
        }
    }

    var kind: Kind
    var stage: Dashboard.Stage?
    var label: String
    var detail: String

    /// The automations that are on in the workspace. `addRelation` is not
    /// among them: it is on by default and starts no work.
    static func list(for workspace: WorkspaceConfig) -> [DashboardAutomation] {
        Kind.allCases.compactMap { kind in
            text(kind, workspace).map {
                DashboardAutomation(kind: kind, stage: kind.stage, label: $0.label, detail: $0.detail)
            }
        }
    }

    /// What the page says of the automation, or nil while it is off.
    private static func text(_ kind: Kind, _ workspace: WorkspaceConfig) -> (label: String, detail: String)? {
        func isAuto(_ kind: ProposalKind) -> Bool { workspace.autonomy.level(for: kind) == .auto }
        switch kind {
        case .newIssues:
            guard workspace.selection == .new else { return nil }
            return ("New issues", "Agents start on issues created since the last poll")
        case .readyIssues:
            guard workspace.selection == .ready else { return nil }
            let states = workspace.readyStates.map(\.rawValue).joined(separator: ", ")
            return ("Ready issues", "Agents start on every open issue in these states: \(states)")
        case .githubIssues:
            guard workspace.githubIssues else { return nil }
            return ("GitHub issues", "Agents also start on the repository's GitHub issues")
        case .stacking:
            guard workspace.stacking, workspace.maxStackDepth > 1 else { return nil }
            return ("Stacks", "Agents start on top of a blocker's open pull request, up to \(workspace.maxStackDepth) deep")
        case .autoMerge:
            guard workspace.autoMerge else { return nil }
            return ("Auto-merge", "Agents' pull requests merge once CI passes, with no review")
        case .planning:
            guard workspace.planning.enabled else { return nil }
            return ("Planning", "The planning job runs and proposes changes")
        case .createIssues:
            guard isAuto(.createIssue) else { return nil }
            return ("Creates issues", "Proposed issues are created with no review, ready for an agent")
        case .promoteIssues:
            guard isAuto(.promoteIssue) else { return nil }
            return ("Promotes issues", "Issues move from Backlog to Todo with no review")
        case .otherChanges:
            let changes: [(kind: ProposalKind, name: String)] = [
                (.editIssue, "issue edits"), (.closeIssue, "issue closures"), (.changeSpec, "spec changes"),
                (.postProjectUpdate, "project updates"),
            ]
            let names = changes.filter { isAuto($0.kind) }.map(\.name)
            guard !names.isEmpty else { return nil }
            return ("Other changes", "Applied with no review: \(names.joined(separator: ", "))")
        }
    }
}
