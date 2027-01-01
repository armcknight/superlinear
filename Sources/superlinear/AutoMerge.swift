import Foundation

/// When the daemon merges an agent's pull request itself, in a workspace
/// with `mergePullRequest` at `auto`. The owner does not review these pull
/// requests, so what GitHub knows decides: the checks, and whether it merges
/// cleanly. The workspace's pull requests merge one at a time, as in a merge
/// queue: each is brought up to date with the default branch, and merges
/// only once CI passes on that, so the default branch only gets code that
/// CI tested together.
enum AutoMerge {
    enum Decision: Equatable {
        /// Squash-merge it, provided its branch still points at `head` and
        /// holds the default branch.
        case merge(head: GitCommit.SHA)
        /// Not yet, for this reason, but nothing needs doing: its checks are
        /// running or not reported yet, or GitHub has not worked out whether
        /// it merges cleanly.
        case pending(String)
        /// Not until something changes, for this reason: a draft, a stacked
        /// pull request, a conflict, or CI failing.
        case blocked(String)
    }

    /// Whether `pullRequest`, an open one from the open listing with its
    /// checks, may merge now. One stacked on another pull request waits for
    /// that one to merge and for the daemon to retarget it at
    /// `defaultBranch`.
    static func decision(for pullRequest: PullRequest, defaultBranch: GitBranch.Name) -> Decision {
        guard pullRequest.state == .open else { return .blocked("it is not open") }
        if pullRequest.isDraft == true { return .blocked("it is a draft") }
        guard let base = pullRequest.baseRefName else { return .blocked("its base branch is unknown") }
        guard base == defaultBranch else { return .blocked("it targets \(base), not \(defaultBranch)") }
        switch pullRequest.mergeable {
        case "MERGEABLE": break
        case "CONFLICTING": return .blocked("it conflicts with \(base)")
        default: return .pending("GitHub has not yet found whether it merges cleanly")
        }
        switch ReviewablePullRequest.checkState(of: pullRequest.statusCheckRollup) {
        case .passing: break
        case .none: return .pending("no CI checks reported yet")
        case .pending: return .pending("CI is running")
        case .failing, .notStarted: return .blocked("CI is failing")
        }
        guard let head = pullRequest.headRefOid else { return .blocked("its head commit is unknown") }
        return .merge(head: head)
    }

    /// An issue awaiting its merge whose open pull request no agent is
    /// working on this poll.
    struct Candidate: Equatable {
        var pending: PendingMerge
        var pullRequest: PullRequest
    }

    struct Plan: Equatable {
        enum Step: Equatable {
            /// The pull request whose turn it is waits for its checks or for
            /// GitHub, for this reason: nothing else happens this poll.
            case wait(Candidate, reason: String)
            /// These may merge, the one whose turn it is first, then the
            /// others oldest first. The first one the daemon can go ahead
            /// with takes the turn.
            case advance([Candidate])
            /// None may merge; no turn.
            case idle
        }

        var step: Step
        /// The pull request whose turn it was, whose CI failed on the commit
        /// the daemon pushed to bring it up to date: for an agent to fix.
        /// The turn passes on meanwhile.
        var fixCI: Candidate? = nil
    }

    /// What the merge queue does this poll, given whose turn it is. A turn
    /// whose pull request is blocked, merged, closed or busy with an agent
    /// ends, and the next pull request in line takes it.
    static func plan(turn: Turn?, candidates: [Candidate], defaultBranch: GitBranch.Name) -> Plan {
        let current = turn.flatMap { turn in
            candidates.first { $0.pending.issueId == turn.issueId && $0.pullRequest.number == turn.number }
        }
        if let current, case .pending(let reason) = decision(for: current.pullRequest, defaultBranch: defaultBranch) {
            return Plan(step: .wait(current, reason: reason))
        }
        // Failing on the daemon's own update: the base broke it, and no agent
        // that worked on it before saw that. A run the spending limit kept
        // from starting looks the same here; the agent's prompt tells it to
        // change no code for that.
        let fixCI = current.flatMap { current -> Candidate? in
            guard let pushed = turn?.updatedHead, current.pullRequest.headRefOid == pushed,
                  ReviewablePullRequest.checkState(of: current.pullRequest.statusCheckRollup) == .failing
            else { return nil }
            return current
        }
        let ready = candidates
            .filter { if case .merge = decision(for: $0.pullRequest, defaultBranch: defaultBranch) { true } else { false } }
            .sorted { $0.pullRequest.number < $1.pullRequest.number }
        let ordered = ready.filter { $0 == current } + ready.filter { $0 != current }
        return Plan(step: ordered.isEmpty ? .idle : .advance(ordered), fixCI: fixCI)
    }

    /// The pull request the merge queue works on: brought up to date with
    /// the default branch, and waiting for CI on that to merge. Kept in the
    /// state file, so the queue keeps its place across polls and restarts.
    struct Turn: Codable, Sendable, Equatable {
        var issueId: LinearIssue.ID
        var number: PullRequest.Number
        /// The commit the daemon pushed when it merged the base branch in,
        /// whose CI decides the merge. Nil when the branch was up to date.
        var updatedHead: GitCommit.SHA? = nil
    }

    /// Squash-merges pull request `number`, as the repositories do, only if
    /// its branch is still at `head`, the commit whose checks passed. The
    /// branch stays, so the pull request keeps its commits and history.
    /// `--admin` passes a rule that requires a review where admins may
    /// bypass it: agents open pull requests as the owner, whose own approval
    /// GitHub never counts, and with `mergePullRequest` at `auto` no one
    /// else reviews them. The daemon checked CI and conflicts itself.
    static func mergeArguments(number: PullRequest.Number, head: GitCommit.SHA) -> [String] {
        ["gh", "pr", "merge", "\(number)", "--squash", "--admin", "--match-head-commit", head.rawValue]
    }
}
