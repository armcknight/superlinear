import Foundation
import Testing
@testable import superlinear

// GitHub and Linear add values to their enums. A value this build does not
// know must not fail the poll or the query that reads it: it decodes as nil.
@Suite("Enums decoded from GitHub and Linear")
struct ExternalEnumTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(json.utf8))
    }

    @Test("A Linear state type decodes, and one Linear adds later is nil")
    func linearStateType() throws {
        let known = try decode(LinearQuery.EditableIssueData.State.self, #"{"type": "duplicate"}"#)
        let added = try decode(LinearQuery.EditableIssueData.State.self, #"{"type": "archived"}"#)
        #expect(known.type == .duplicate)
        #expect(added.type == nil)
        #expect(!LinearStateType.isClosed(nil))
    }

    @Test("A team's state of a type Linear adds later is not one a new issue goes to")
    func teamStateOfUnknownType() throws {
        let team = try decode(LinearQuery.TeamStatesData.State.self, #"{"id": "s", "type": "archived", "position": 1}"#)
        #expect(team.type == nil)
    }

    @Test("A Linear relation type decodes, and a relation of a type Linear adds later is left out of the planning issue")
    func linearRelationType() throws {
        let node = try decode(LinearQuery.PlanningIssueNode.self, """
        {"id": "i", "identifier": "SPL-1", "title": "t", "description": null, "url": null, "priority": 0,
         "updatedAt": "2026-10-16T09:00:00Z", "state": {"name": "Todo", "type": "unstarted"},
         "team": {"id": "t", "key": "SPL"}, "project": null, "projectMilestone": null, "labels": {"nodes": []},
         "relations": {"nodes": [{"type": "blocks", "relatedIssue": {"identifier": "SPL-2"}},
                                 {"type": "parent", "relatedIssue": {"identifier": "SPL-3"}}]},
         "inverseRelations": {"nodes": [{"type": "parent", "issue": {"identifier": "SPL-4"}}]}}
        """)
        #expect(node.relations.nodes.map(\.type) == [.blocks, nil])
        #expect(node.planningIssue.relations == [PlanningRelation(type: .blocks, identifier: "SPL-2", direction: .outgoing)])
    }

    @Test("A workflow run status and conclusion GitHub adds later are nil, and the run counts as started")
    func workflowRunStatus() async throws {
        let run = try decode(WorkflowRunSummary.self, """
        {"databaseId": 8, "headBranch": "b", "status": "brand_new", "conclusion": "brand_new",
         "createdAt": "2026-10-16T09:00:00Z", "attempt": 2}
        """)
        #expect(run.status == nil)
        #expect(run.conclusion == nil)
        #expect(await SpendingLimit.probeResult(run, rerunFrom: 1, stopped: { true }) == .started)
        #expect(WorkflowRun.Conclusion.parse("timed_out") == .timedOut)
    }

    @Test("A pull request state GitHub adds later is nil, and its branch is not stale")
    func pullRequestState() throws {
        let pullRequests = try PullRequestChecker.decodePullRequests(
            Data(#"[{"number": 1, "state": "QUEUED", "url": "u", "headRefName": "b"}]"#.utf8))
        #expect(pullRequests.map(\.state) == [nil])
        let stale = StaleBranches.find(
            branches: [StaleBranches.LocalBranch(name: "b", lastCommit: nil, worktree: "/repo/worktrees/b")],
            pullRequests: pullRequests, protected: [], inFlight: [], worktreesRoot: "/repo/worktrees")
        #expect(stale.isEmpty)
        let issue = LinearIssueStatus(
            id: "a", identifier: "SPL-1", title: "", branchName: "b", state: .init(name: "In Progress", type: .started))
        #expect(StartedIssueSweep.completingMerge(issue, pullRequests) == nil)
    }

    @Test("A planning context written with the old unknown state type still decodes")
    func oldPlanningIssue() throws {
        let issue = try decode(PlanningIssue.self, """
        {"id": "i", "identifier": "SPL-1", "title": "t", "description": "", "stateName": "Todo", "stateType": "unknown",
         "teamId": "t", "teamKey": "SPL", "labels": [], "relations": [], "updatedAt": "2026-10-16T09:00:00Z"}
        """)
        #expect(issue.stateType == nil)
    }

    @Test("An issue's state type Linear adds later is nil, and the issue counts as open")
    func issueStatusStateType() throws {
        let issue = try decode(LinearIssueStatus.self, """
        {"id": "a", "identifier": "SPL-1", "title": "", "branchName": "b", "state": {"name": "Queued", "type": "brand_new"}}
        """)
        #expect(issue.state.type == nil)
        #expect(!issue.isClosed)
        #expect(!issue.isCompleted)
    }
}
