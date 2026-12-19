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
        state: PullRequest.State = .open, draft: Bool? = false, base: String? = "main", mergeable: String? = "MERGEABLE",
        checks: [ReviewablePullRequest.Check]? = nil, head: String? = "abc1234"
    ) -> PullRequest {
        PullRequest(
            number: 7, url: "https://github.com/o/r/pull/7", state: state, headRefName: "b", isDraft: draft,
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
        #expect(AutoMerge.decision(for: pullRequest(draft: true), defaultBranch: "main") == .wait("it is a draft"))
        #expect(AutoMerge.decision(for: pullRequest(base: "b-SL-1"), defaultBranch: "main")
            == .wait("it targets b-SL-1, not main"))
        #expect(AutoMerge.decision(for: pullRequest(state: .merged), defaultBranch: "main") == .wait("it is not open"))
        #expect(AutoMerge.decision(for: pullRequest(base: nil), defaultBranch: "main") == .wait("its base branch is unknown"))
    }

    @Test("A conflict, or a mergeable state GitHub has not worked out, waits")
    func waitsForMergeable() {
        #expect(AutoMerge.decision(for: pullRequest(mergeable: "CONFLICTING"), defaultBranch: "main")
            == .wait("it conflicts with main"))
        #expect(AutoMerge.decision(for: pullRequest(mergeable: "UNKNOWN"), defaultBranch: "main")
            == .wait("GitHub has not yet found whether it merges cleanly"))
        #expect(AutoMerge.decision(for: pullRequest(mergeable: nil), defaultBranch: "main")
            == .wait("GitHub has not yet found whether it merges cleanly"))
    }

    @Test("CI running, failing, or not reported yet, waits")
    func waitsForChecks() {
        let running: [ReviewablePullRequest.Check] = [.init(status: "IN_PROGRESS")]
        let failing: [ReviewablePullRequest.Check] = passing + [.init(status: "COMPLETED", conclusion: "FAILURE")]
        #expect(AutoMerge.decision(for: pullRequest(checks: running), defaultBranch: "main") == .wait("CI is running"))
        #expect(AutoMerge.decision(for: pullRequest(checks: failing), defaultBranch: "main") == .wait("CI is failing"))
        #expect(AutoMerge.decision(for: pullRequest(checks: []), defaultBranch: "main") == .wait("no CI checks reported"))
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
    }
}
