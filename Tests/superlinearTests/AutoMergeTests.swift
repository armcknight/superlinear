import Foundation
import Testing
@testable import superlinear

// With `mergePullRequest` at `auto`, no one reviews the pull requests before they land on
// the default branch, so a merge waits for everything GitHub can tell.
@Suite("Auto-merge")
struct AutoMergeTests {
    private func workspace(_ extra: String) throws -> WorkspaceConfig {
        let json = #"{"workspaces": [{"name": "w", "apiKey": "k", "repoPath": "~/r"\#(extra)}]}"#
        return try #require(try Config.decoded(from: Data(json.utf8)).workspaces.first)
    }

    private let passing: [ReviewablePullRequest.Check] = [.init(status: "COMPLETED", conclusion: "SUCCESS")]

    private func pullRequest(
        _ number: PullRequest.Number = 7, state: PullRequest.State = .open, draft: Bool? = false, base: GitBranch.Name? = "main", mergeable: String? = "MERGEABLE",
        checks: [ReviewablePullRequest.Check]? = nil, head: GitCommit.SHA? = "abc1234"
    ) -> PullRequest {
        PullRequest(
            number: number, url: "https://github.com/o/r/pull/\(number)", state: state, headRefName: "b", isDraft: draft,
            headRefOid: head, baseRefName: base, mergeable: mergeable, statusCheckRollup: checks ?? passing
        )
    }

    @Test("Config: mergePullRequest in autonomy is review by default, auto merges, and never is an error")
    func config() throws {
        #expect(try workspace("").autoMerge == false)
        #expect(try workspace(#", "autonomy": {"mergePullRequest": "review"}"#).autoMerge == false)
        let auto = try workspace(#", "autonomy": {"mergePullRequest": "auto", "createIssue": "auto"}"#)
        #expect(auto.autoMerge)
        #expect(auto.autonomy.level(for: .createIssue) == .auto)
        #expect(throws: DecodingError.self) { try workspace(#", "autonomy": {"mergePullRequest": "never"}"#) }
    }

    @Test("An open pull request on the default branch, merging cleanly, with CI passing, merges at its head")
    func merges() {
        #expect(AutoMerge.decision(for: pullRequest(), defaultBranch: "main") == .merge(head: "abc1234"))
    }

    @Test("A draft, a stacked pull request, and one closed or merged wait")
    func waitsForShape() {
        #expect(AutoMerge.decision(for: pullRequest(draft: true), defaultBranch: "main") == .blocked("it is a draft"))
        #expect(AutoMerge.decision(for: pullRequest(base: "b-SL-1"), defaultBranch: "main")
            == .blocked("it targets b-SL-1, not main"))
        #expect(AutoMerge.decision(for: pullRequest(state: .merged), defaultBranch: "main") == .blocked("it is not open"))
        #expect(AutoMerge.decision(for: pullRequest(base: nil), defaultBranch: "main") == .blocked("its base branch is unknown"))
    }

    @Test("A conflict blocks; a mergeable state GitHub has not worked out is pending")
    func waitsForMergeable() {
        #expect(AutoMerge.decision(for: pullRequest(mergeable: "CONFLICTING"), defaultBranch: "main")
            == .blocked("it conflicts with main"))
        #expect(AutoMerge.decision(for: pullRequest(mergeable: "UNKNOWN"), defaultBranch: "main")
            == .pending("GitHub has not yet found whether it merges cleanly"))
        #expect(AutoMerge.decision(for: pullRequest(mergeable: nil), defaultBranch: "main")
            == .pending("GitHub has not yet found whether it merges cleanly"))
    }

    @Test("CI running or not reported yet is pending; CI failing blocks")
    func waitsForChecks() {
        let running: [ReviewablePullRequest.Check] = [.init(status: "IN_PROGRESS")]
        let failing: [ReviewablePullRequest.Check] = passing + [.init(status: "COMPLETED", conclusion: "FAILURE")]
        #expect(AutoMerge.decision(for: pullRequest(checks: running), defaultBranch: "main") == .pending("CI is running"))
        #expect(AutoMerge.decision(for: pullRequest(checks: failing), defaultBranch: "main") == .blocked("CI is failing"))
        #expect(AutoMerge.decision(for: pullRequest(checks: []), defaultBranch: "main") == .pending("no CI checks reported yet"))
    }

    private func candidate(_ number: PullRequest.Number, checks: [ReviewablePullRequest.Check]? = nil, mergeable: String = "MERGEABLE") -> AutoMerge.Candidate {
        AutoMerge.Candidate(
            pending: PendingMerge(
                issueId: "id-\(number)", identifier: "SL-\(number)", branchName: "b-\(number)",
                reviewsHandledThrough: nil, conflictAttempt: nil, stack: nil),
            pullRequest: pullRequest(number, mergeable: mergeable, checks: checks))
    }

    private func turn(_ number: PullRequest.Number) -> AutoMerge.Turn { AutoMerge.Turn(issueId: "id-\(number)", number: number) }

    @Test("With no turn, the ready pull requests go oldest first; blocked and pending ones are left out")
    func queueOrder() {
        let running: [ReviewablePullRequest.Check] = [.init(status: "IN_PROGRESS")]
        let failing: [ReviewablePullRequest.Check] = [.init(status: "COMPLETED", conclusion: "FAILURE")]
        let plan = AutoMerge.plan(
            turn: nil,
            candidates: [candidate(9), candidate(3), candidate(5, checks: running), candidate(4, checks: failing), candidate(6, mergeable: "CONFLICTING")],
            defaultBranch: "main")
        #expect(plan.step == .advance([candidate(3), candidate(9)]))
        #expect(plan.fixCI == nil)
    }

    @Test("While the pull request whose turn it is waits for CI or GitHub, nothing else happens")
    func queueWaits() {
        let running: [ReviewablePullRequest.Check] = [.init(status: "IN_PROGRESS")]
        let current = candidate(9, checks: running)
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3), current], defaultBranch: "main").step
            == .wait(current, reason: "CI is running"))
        let unchecked = candidate(9, checks: [])
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3), unchecked], defaultBranch: "main").step
            == .wait(unchecked, reason: "no CI checks reported yet"))
        let unknown = candidate(9, mergeable: "UNKNOWN")
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3), unknown], defaultBranch: "main").step
            == .wait(unknown, reason: "GitHub has not yet found whether it merges cleanly"))
    }

    @Test("The pull request whose turn it is goes first once ready; a blocked or missing one passes the turn on")
    func queueTurn() {
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3), candidate(9)], defaultBranch: "main").step
            == .advance([candidate(9), candidate(3)]))
        let failing: [ReviewablePullRequest.Check] = [.init(status: "COMPLETED", conclusion: "FAILURE")]
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3), candidate(9, checks: failing)], defaultBranch: "main").step
            == .advance([candidate(3)]))
        #expect(AutoMerge.plan(turn: turn(9), candidates: [candidate(3)], defaultBranch: "main").step == .advance([candidate(3)]))
        #expect(AutoMerge.plan(turn: turn(9), candidates: [], defaultBranch: "main").step == .idle)
    }

    @Test("CI failing on the commit the daemon pushed asks for an agent, and the turn passes on")
    func queueFixesCI() {
        let failing: [ReviewablePullRequest.Check] = [.init(status: "COMPLETED", conclusion: "FAILURE")]
        var updated = turn(9)
        updated.updatedHead = "abc1234"
        let broken = candidate(9, checks: failing)
        let plan = AutoMerge.plan(turn: updated, candidates: [candidate(3), broken], defaultBranch: "main")
        #expect(plan.fixCI == broken)
        #expect(plan.step == .advance([candidate(3)]))
        // Failing on a commit the daemon did not push, or with no update, is
        // for whoever pushed it.
        updated.updatedHead = "other"
        #expect(AutoMerge.plan(turn: updated, candidates: [broken], defaultBranch: "main").fixCI == nil)
        #expect(AutoMerge.plan(turn: turn(9), candidates: [broken], defaultBranch: "main").fixCI == nil)
        // A run that could not start, as at the spending limit, looks the same;
        // the agent's prompt tells it to change no code for that.
        updated.updatedHead = "abc1234"
        let notStarted = candidate(9, checks: [.init(status: "COMPLETED", conclusion: "STARTUP_FAILURE")])
        #expect(AutoMerge.plan(turn: updated, candidates: [notStarted], defaultBranch: "main").fixCI == notStarted)
    }

    @Test("A CI fix run gets its own prompt, status section and activity, and keeps the review baseline")
    func ciFixRun() throws {
        let handled = Date(timeIntervalSince1970: 1_000)
        let request = CIFailureRequest(
            number: 7, url: "https://github.com/o/r/pull/7", baseBranch: "main", head: "abc1234", reviewsHandledThrough: handled)
        let run = AgentRun(
            issueId: "id-7", identifier: "SL-7", branchName: "b-7", sessionId: "s", queuedAt: Date(), ciFailure: request)
        let prompt = AgentRunner.prompt(for: run)
        #expect(prompt.contains("pushed commit abc1234"))
        #expect(prompt.contains("gh pr checks 7"))
        #expect(prompt.contains("Do not rebase and do not force-push"))
        #expect(TaskCategory.of(run: run, running: false, issue: nil, pullRequest: nil, pending: nil) == .fixingCI)
        #expect(TaskCategory.fixingCI.name == "fixing-ci")
        #expect(ActivityEvent.finished(run, status: 0).kind == .ciFixed)
        var launched = run
        launched.launchedAt = Date(timeIntervalSince1970: 2_000)
        #expect(PendingMerge(launched).reviewsHandledThrough == handled)
    }

    @Test("The turn is kept in the state file, and an older state file has none")
    func turnInState() throws {
        var workspace = WorkspaceState()
        workspace.autoMergeTurn = AutoMerge.Turn(issueId: "id-9", number: 9, updatedHead: "abc1234")
        let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(workspace))
        #expect(decoded.autoMergeTurn?.updatedHead == "abc1234")
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"processedIssueIds": [], "lastPollTimestamp": 0}"#.utf8))
        #expect(old.autoMergeTurn == nil)
    }

    @Test("The merge squashes as an admin, past a review rule, only at the head whose checks passed, and keeps the branch")
    func mergeArguments() {
        let arguments = AutoMerge.mergeArguments(number: 7, head: "abc1234")
        #expect(arguments == ["gh", "pr", "merge", "7", "--squash", "--admin", "--match-head-commit", "abc1234"])
        #expect(!arguments.contains("--delete-branch"))
    }

    @Test("The open listing asks for checks and draft flags only for automatic merges")
    func listing() {
        let plain = PullRequestChecker.listOpenArguments.last?.split(separator: ",") ?? []
        let withChecks = PullRequestChecker.listOpenWithChecksArguments.last?.split(separator: ",") ?? []
        #expect(!plain.contains("statusCheckRollup"))
        #expect(withChecks.contains("statusCheckRollup"))
        #expect(withChecks.contains("isDraft"))
        #expect(Set(plain).isSubset(of: Set(withChecks)))
        #expect(Array(PullRequestChecker.listOpenWithChecksArguments.dropLast()) == Array(PullRequestChecker.listOpenArguments.dropLast()))
    }

    @Test("The activity line names the issue and the pull request")
    func activity() {
        let event = ActivityEvent(time: Date(), kind: .autoMerged, identifier: "SL-7", detail: "https://github.com/o/r/pull/7")
        #expect(event.rendered == "merged SL-7's pull request: https://github.com/o/r/pull/7")
        let updated = ActivityEvent(time: Date(), kind: .updatedForMerge, identifier: "SL-7", detail: "https://github.com/o/r/pull/7")
        #expect(updated.rendered == "brought SL-7's pull request up to date to merge it: https://github.com/o/r/pull/7")
    }
}
