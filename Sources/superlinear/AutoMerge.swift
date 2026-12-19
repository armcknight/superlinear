import Foundation

/// When the daemon merges an agent's pull request itself, in a workspace
/// with `mergePullRequest` at `auto`. The owner does not review these pull requests, so
/// what GitHub knows decides: the checks, and whether it merges cleanly.
enum AutoMerge {
    enum Decision: Equatable {
        /// Squash-merge it, provided its branch still points at `head`.
        case merge(head: String)
        /// Not yet, for this reason. Checked again next poll.
        case wait(String)
    }

    /// Whether `pullRequest`, an open one from the open listing with its
    /// checks, merges now. One stacked on another pull request waits for that
    /// one to merge and for the daemon to retarget it at `defaultBranch`.
    static func decision(for pullRequest: PullRequest, defaultBranch: String) -> Decision {
        guard pullRequest.state == .open else { return .wait("it is not open") }
        if pullRequest.isDraft == true { return .wait("it is a draft") }
        guard let base = pullRequest.baseRefName else { return .wait("its base branch is unknown") }
        guard base == defaultBranch else { return .wait("it targets \(base), not \(defaultBranch)") }
        switch pullRequest.mergeable {
        case "MERGEABLE": break
        case "CONFLICTING": return .wait("it conflicts with \(base)")
        default: return .wait("GitHub has not yet found whether it merges cleanly")
        }
        switch ReviewablePullRequest.checkState(of: pullRequest.statusCheckRollup) {
        case .passing: break
        case .none: return .wait("no CI checks reported")
        case .pending: return .wait("CI is running")
        case .failing, .notStarted: return .wait("CI is failing")
        }
        guard let head = pullRequest.headRefOid else { return .wait("its head commit is unknown") }
        return .merge(head: head)
    }

    /// Squash-merges pull request `number`, as the repositories do, only if
    /// its branch is still at `head`, the commit whose checks passed. The
    /// branch stays, so the pull request keeps its commits and history.
    /// `--admin` passes a rule that requires a review where admins may
    /// bypass it: agents open pull requests as the owner, whose own approval
    /// GitHub never counts, and with `mergePullRequest` at `auto` no one
    /// else reviews them. The daemon checked CI and conflicts itself.
    static func mergeArguments(number: PullRequest.Number, head: String) -> [String] {
        ["gh", "pr", "merge", "\(number)", "--squash", "--admin", "--match-head-commit", head]
    }
}
