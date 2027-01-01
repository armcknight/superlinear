import Foundation

struct WorkspaceProcessor: Sendable {
    let workspace: WorkspaceConfig
    let daemon: Daemon

    func poll() async throws {
        let client = LinearClient(apiKey: workspace.apiKey)
        // Before the query, so an issue created while it runs is not missed.
        let pollTime = Date()

        await daemon.takeInPlanning(workspace: workspace.name)
        let candidates = try await fetchCandidates(client: client)
        let handled = await daemon.handledIssueIds(workspace: workspace.name)
        var plan = IssueSelection.plan(candidates, workspace: workspace, handled: handled, stackBases: [:])
        // Each step checks first, as one hitting the rate limit pauses the rest.
        let listing = PullRequestListing(
            repoPath: NSString(string: workspace.repoPath).expandingTildeInPath, withChecks: workspace.autoMerge)
        if workspace.stacking, !plan.blocked.isEmpty, await daemon.gitHubAvailable() {
            let bases = await stackBases(for: plan, listing: listing)
            if !bases.isEmpty {
                plan = IssueSelection.plan(candidates, workspace: workspace, handled: handled, stackBases: bases)
            }
        }
        await daemon.recordWaiting(plan, workspace: workspace.name)

        if plan.start.isEmpty {
            log("No issues to start")
        } else {
            log("Found \(plan.start.count) issue(s) to start")
        }

        let comments = await startingComments(of: plan.start, client: client)
        for (index, issue) in plan.start.enumerated() {
            // Apart, so they start in the plan's order.
            let queuedAt = pollTime.addingTimeInterval(Double(index) / 1000)
            await daemon.enqueueAgent(
                for: issue, workspace: workspace, queuedAt: queuedAt, stack: plan.stacked[issue.id], comments: comments[issue.id])
        }

        await daemon.updateLastPoll(pollTime, workspace: workspace.name)
        await daemon.reviewProposals(workspace, now: Date())
        let ownerComments = await readOwnerComments(client: client)
        await checkSpecComments(client: client)
        await daemon.planIfDue(workspace, now: Date())
        await checkTestFlightFeedback(client: client)

        if workspace.githubIssues, await daemon.gitHubAvailable() { await pollGitHubIssues() }
        if await daemon.gitHubAvailable() { await linkRunningAgentsPullRequests(client: client, listing: listing) }
        if await daemon.gitHubAvailable() { await checkPullRequests(client: client, listing: listing, comments: ownerComments) }
        if await daemon.gitHubAvailable() { await sweepStartedIssues(client: client, listing: listing) }
        if await daemon.gitHubAvailable() { await checkSpendingLimit(listing: listing) }
        if await daemon.gitHubAvailable() { await checkDefaultBranchWorkflows(client: client, repoPath: listing.repoPath) }
    }

    /// The comments of the issues about to start, for their agents' prompts,
    /// so an agent does not depend on what `linctl issue get` prints. An
    /// issue with none, or whose comments could not be read, has no entry.
    private func startingComments(of issues: [LinearIssue], client: LinearClient) async -> [LinearIssue.ID: CommentContext] {
        guard !issues.isEmpty else { return [:] }
        do {
            let found = try await client.issueComments(ids: issues.map(\.id))
            return Dictionary(
                found.filter { !$0.comments.isEmpty }.map { ($0.id, CommentContext(comments: $0.comments)) },
                uniquingKeysWith: { a, _ in a })
        } catch {
            await logOnce("Could not read the comments of the issues to start; their agents start without them: \(error)")
            return [:]
        }
    }

    /// Reads the owner's comments on the issues of the watched teams: those
    /// new or changed since the last poll, and those on the issues
    /// superlinear proposed or works on. Queues a session for each fresh
    /// one, and an agent for each issue whose last agent ended without a
    /// pull request and has requests waiting, and returns what is left for
    /// the pull request check: the requests for review agents.
    private func readOwnerComments(client: LinearClient) async -> CommentTriage.Plan? {
        var inputs = await daemon.commentInputs(workspace: workspace.name)
        let checkedAt = Date()
        let (since, backfill) = await daemon.ownerCommentsSince(workspace: workspace.name, now: checkedAt)
        let plan: CommentTriage.Plan
        do {
            let viewer = try await daemon.viewerId(workspace: workspace, client: client)
            let hits = try await client.ownerComments(viewer: viewer, since: since)
            let found = CommentTriage.found(
                hits, teamIds: workspace.watchedTeams, backfill: backfill,
                excluded: backfill ? await daemon.issuesWithOldRule(workspace: workspace.name) : [])
            for line in found.skipped { await logOnce(line) }
            inputs.found = found.issueIds
            inputs.foundSince = since
            let ids = CommentTriage.issueIds(inputs, now: checkedAt)
            guard !ids.isEmpty else {
                await daemon.recordOwnerCommentsChecked(checkedAt, workspace: workspace.name)
                return nil
            }
            plan = CommentTriage.plan(inputs, issues: try await client.issueComments(ids: ids), viewer: viewer, now: checkedAt)
        } catch {
            await logOnce("Could not read the owner's comments, trying again each poll: \(error)")
            return nil
        }
        if backfill { log("Looked for the owner's comments on every issue since \(ISO8601DateFormatter().string(from: since))") }
        await daemon.recordCommentWatch(plan, workspace: workspace.name)
        await daemon.recordOwnerCommentsChecked(checkedAt, workspace: workspace.name)
        for line in plan.skipped { await logOnce(line) }
        for agent in plan.newAgents where await daemon.enqueueCommentAgent(agent, workspace: workspace) {
            await removeNeedsHuman(from: agent.issueId, client: client)
        }
        if !plan.answers.isEmpty {
            log("Found \(plan.answers.count) comment(s) from the owner on pending proposals")
            await daemon.queueCommentAnswers(plan.answers.map { CommentQuestion($0, since: checkedAt) }, workspace: workspace)
        }
        if !plan.issueAnswers.isEmpty {
            log("Found \(plan.issueAnswers.count) comment(s) from the owner on issues")
            await daemon.queueCommentAnswers(plan.issueAnswers.map { CommentQuestion($0, since: checkedAt) }, workspace: workspace)
        }
        return plan
    }

    /// Queues a session for each new comment from the owner on the spec
    /// document.
    private func checkSpecComments(client: LinearClient) async {
        guard let id = workspace.planning.specDocumentId else { return }
        do {
            let viewer = try await daemon.viewerId(workspace: workspace, client: client)
            let document = try await client.documentComments(id: id)
            let questions = await daemon.specQuestions(
                document, url: workspace.planning.specDocumentURL, viewer: viewer, workspace: workspace.name, now: Date())
            guard !questions.isEmpty else { return }
            log("Found \(questions.count) comment(s) from the owner on the spec document")
            await daemon.queueCommentAnswers(questions, workspace: workspace)
        } catch {
            await logOnce("Could not read the comments on the spec document, trying again each poll: \(error)")
        }
    }

    /// The pull requests the plan's blocked issues may stack on: for each
    /// issue with one open blocker whose agent has ended, that blocker's open
    /// pull request, when it is not a draft, its CI passes, and the stack
    /// stays within `maxStackDepth`. One `gh` call per such blocker.
    private func stackBases(for plan: IssueSelectionPlan, listing: PullRequestListing) async -> [LinearIssue.Identifier: StackBase] {
        let watched = await daemon.pendingMergesByIdentifier(workspace: workspace.name)
        let blockers = Set(plan.blocked.values.compactMap { $0.blockers.count == 1 ? $0.blockers.first : nil })
        var bases: [LinearIssue.Identifier: StackBase] = [:]
        for blocker in blockers.sorted() {
            guard let pending = watched[blocker] else { continue }
            let pullRequest: PullRequest?
            do {
                pullRequest = try await listing.checker.stackBase(branch: pending.branchName, repoPath: listing.repoPath)
            } catch {
                if await pausedForRateLimit(error, repoPath: listing.repoPath) { return bases }
                await logOnce("Could not look up \(blocker)'s pull request to stack on it: \(error)")
                continue
            }
            switch Stacking.base(on: pending, pullRequest: pullRequest, maxDepth: workspace.maxStackDepth) {
            case .success(let base):
                bases[blocker] = base
            case .failure(let reason):
                let dependents = plan.blocked.values.filter { $0.blockers == [blocker] }.map(\.identifier.rawValue).sorted()
                await logOnce("\(dependents.joined(separator: ", ")) cannot stack on \(blocker) yet: \(reason)")
            }
        }
        return bases
    }

    /// Finds the CI runs of open pull requests and of the default branch that
    /// the GitHub Actions spending limit stopped, in a private repository. While
    /// there are any, reruns the failed jobs of one each hour; once its jobs
    /// start, or those of a run the owner reran by hand, the limit was raised,
    /// and the others are rerun too.
    private func checkSpendingLimit(listing: PullRequestListing) async {
        let repoPath = listing.repoPath
        do {
            guard try await daemon.repositoryIsPrivate(workspace: workspace.name, repoPath: repoPath) else { return }
            var stop = await daemon.spendingLimitStop(workspace: workspace.name)
            let runs = try SpendingLimit.listRuns(in: repoPath)

            // A stopped run rerun since the last poll, by the daemon or by the
            // owner, tells whether the limit was raised. The probe is read
            // first, and waited for; the others only count once they ran.
            for watched in stop?.watched ?? [] {
                let current = runs.first { $0.databaseId == watched.id }
                let result = await SpendingLimit.probeResult(current, rerunFrom: watched.attempt) {
                    guard let current else { return nil }
                    return try? await wasStopped(current, repoPath: repoPath)
                }
                let isProbe = watched.id == stop?.probe?.id
                switch result {
                case .pending where isProbe:
                    return
                case .pending:
                    break
                case .started:
                    let who = isProbe ? "The rerun of" : "A rerun by hand of"
                    log("\(who) CI run \(watched.id) on \(watched.branch) started its jobs, so the spending limit was raised")
                    for other in stop?.othersToRerun(after: watched) ?? [] {
                        do {
                            try SpendingLimit.rerunFailedJobs(runId: other.id, in: repoPath)
                            log("  Reran the failed jobs of CI run \(other.id) on \(other.branch)")
                        } catch {
                            log("  Could not rerun CI run \(other.id) on \(other.branch): \(error)")
                        }
                    }
                    await daemon.recordSpendingLimitStop(nil, workspace: workspace.name)
                    return
                case .stillStopped where isProbe:
                    stop?.probe = nil
                case .stillStopped:
                    break
                }
            }

            let openBranches = try await listing.allPullRequests().filter { $0.state == .open }.compactMap(\.headRefName)
            let defaultBranch = Git.defaultBranch(in: repoPath)
            var stopped: [StoppedRun] = []
            for run in SpendingLimit.failingRuns(runs, branches: Set(openBranches + [defaultBranch].compactMap { $0 })) {
                if try await wasStopped(run, repoPath: repoPath) { stopped.append(StoppedRun(run)) }
            }
            let now = Date()
            stop = SpendingLimitStop.updated(stop, stopped: stopped, now: now)
            if var current = stop, let probe = current.runToProbe(now: now) {
                try SpendingLimit.rerunFailedJobs(runId: probe.id, in: repoPath)
                log("Reran the failed jobs of CI run \(probe.id) on \(probe.branch) to see whether the spending limit was raised")
                current.probe = probe
                current.lastRerunAt = now
                stop = current
            }
            await daemon.recordSpendingLimitStop(stop, workspace: workspace.name)
        } catch {
            if await pausedForRateLimit(error, repoPath: repoPath) { return }
            await logOnce("Could not check CI for the GitHub Actions spending limit: \(error)")
        }
    }

    /// Whether the spending limit stopped the run's latest attempt, from its
    /// annotations, read once per attempt.
    private func wasStopped(_ run: WorkflowRunSummary, repoPath: String) async throws -> Bool {
        let key = "\(repoPath)#\(run.databaseId):\(run.attempt ?? 1)"
        if let known = await daemon.stopClassification(key) { return known }
        let stopped = try SpendingLimit.wasStopped(runId: run.databaseId, in: repoPath)
        await daemon.recordStopClassification(stopped, key: key)
        return stopped
    }

    /// Proposes an issue for each workflow whose latest run on the default
    /// branch failed. Each failed run is screened once.
    private func checkDefaultBranchWorkflows(client: LinearClient, repoPath: String) async {
        let branch = Git.defaultBranch(in: repoPath) ?? "main"
        let runs: [WorkflowRun]
        do {
            let output = try await PullRequestChecker().run(WorkflowFailures.listArguments(branch: branch), in: repoPath)
            runs = try WorkflowFailures.decodeRuns(output)
        } catch {
            if await pausedForRateLimit(error, repoPath: repoPath) { return }
            await logOnce("Could not list the workflow runs on \(branch): \(error)")
            return
        }
        // A run the spending limit stopped is not a failure to propose: the
        // daemon reruns it once the limit is raised.
        let stopped = Set(await daemon.spendingLimitStop(workspace: workspace.name)?.runs.map(\.id) ?? [])
        var failing: [WorkflowRun] = []
        for run in WorkflowFailures.failing(runs) where !WorkflowFailures.isStopped(run, stopped: stopped) {
            if await daemon.screenWorkflowRun(run.url ?? "") { failing.append(run) }
        }
        guard !failing.isEmpty else { return }
        let teamId: LinearTeam.ID
        do {
            teamId = try await client.proposalTeamId(teamIds: workspace.teamIds)
        } catch {
            for run in failing { await daemon.unscreenWorkflowRun(run.url ?? "") }
            await logOnce("Could not find a team for proposals about failing workflows: \(error)")
            return
        }
        for run in failing {
            log("The \(run.workflowName ?? "unnamed") workflow fails on \(branch): \(run.url ?? "")")
            do {
                try await daemon.propose(WorkflowFailures.draft(run, branch: branch, teamId: teamId), workspace: workspace)
            } catch {
                await daemon.unscreenWorkflowRun(run.url ?? "")
                await logOnce("Could not propose an issue for the failing \(run.workflowName ?? "unnamed") workflow: \(error)")
            }
        }
    }

    /// Once a day, for a project with the `apple-app` component, proposes an
    /// issue for each item of TestFlight feedback and each crash report
    /// testers sent since the last check, with its screenshots or crash log
    /// to attach. Each item is read once.
    private func checkTestFlightFeedback(client: LinearClient) async {
        let now = Date()
        let check = await daemon.testFlightCheck(workspace: workspace.name)
        guard check.isDue(now: now), let bundleId = TemplatrRecord.appleAppBundleId(repoPath: workspace.repoPath) else { return }
        let since = check.since(now: now)
        do {
            let key = try AppStoreConnectKey.fromKeychain()
            let asc = AppStoreConnectClient(key: key)
            let appId = try await asc.appId(bundleId: bundleId)
            var items: [TestFlightFeedback] = []
            for kind in [TestFlightFeedback.Kind.screenshot, .crash] {
                items += try await asc.feedback(kind, appId: appId, since: since)
            }
            let fresh = items.filter { check.seen[$0.id] == nil }
                .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
            if !fresh.isEmpty {
                log("Found \(fresh.count) new item(s) of TestFlight feedback for \(bundleId)")
                let teamId = try await client.proposalTeamId(teamIds: workspace.teamIds)
                for item in fresh {
                    let attachments = await TestFlightAttachments.fetch(item, client: asc, workspace: workspace.name)
                    do {
                        try await daemon.propose(item.draft(teamId: teamId, attachments: attachments), workspace: workspace)
                        await daemon.recordTestFlightItem(item.id, sentAt: item.createdAt, workspace: workspace.name)
                    } catch {
                        // Not recorded: the next check reads it again.
                        await logOnce("Could not propose an issue for TestFlight \(item.kind.rawValue) \(item.id): \(error)")
                    }
                }
            }
            TestFlightFiles.prune(now: now)
            // After the items, so a failed one is read again at the next check.
            let current = await daemon.testFlightCheck(workspace: workspace.name)
            let failed = fresh.contains { !current.seen.keys.contains($0.id) }
            await daemon.recordTestFlightCheck(
                failed ? current.failed("some items could not be proposed", now: now) : current.succeeded(since: since, now: now),
                workspace: workspace.name)
        } catch {
            await logOnce("Could not read the TestFlight feedback of \(bundleId), trying again in an hour: \(error)")
            await daemon.recordTestFlightCheck(check.failed("\(error)", now: now), workspace: workspace.name)
        }
    }

    /// Proposes an issue for each `TODO` or `FIXME` line the merged pull
    /// request added that names no issue. Tried once, as the watch ends.
    private func proposeAddedTodos(of pullRequest: PullRequest, pending: PendingMerge, client: LinearClient, repoPath: String) async {
        let todos: [AddedTodos.Todo]
        do {
            let diff = try await PullRequestChecker().run(AddedTodos.diffArguments(number: pullRequest.number), in: repoPath)
            todos = AddedTodos.parse(diff: String(decoding: diff, as: UTF8.self))
        } catch {
            _ = await pausedForRateLimit(error, repoPath: repoPath)
            log("  Could not read the diff of \(pullRequest.url) for added TODOs: \(error)")
            return
        }
        guard !todos.isEmpty else { return }
        log("  \(pullRequest.url) added \(todos.count) TODO or FIXME line(s)")
        // A GitHub issue has no Linear issue: its TODOs go to the workspace's
        // proposal team, and follow from no issue.
        let teamId: LinearTeam.ID
        let issueId: LinearIssue.ID?
        do {
            if pending.gitHubIssue != nil {
                teamId = try await client.proposalTeamId(teamIds: workspace.teamIds)
                issueId = nil
            } else {
                let issue = try await client.editableIssue(id: LinearIssue.ID(rawValue: pending.issueId))
                (teamId, issueId) = (issue.teamId, issue.id)
            }
        } catch {
            log("  Could not look up \(pending.identifier) to propose its added TODOs: \(error)")
            return
        }
        for todo in todos {
            let draft = AddedTodos.draft(
                todo, pullRequest: pullRequest, agentIssue: pending.identifier, issueId: issueId, teamId: teamId
            )
            do {
                try await daemon.propose(draft, workspace: workspace)
            } catch {
                log("  Could not propose an issue for the \(todo.marker.rawValue) at \(todo.file):\(todo.line): \(error)")
            }
        }
    }

    /// The issues an agent might start on this poll: in `new` mode, those
    /// created since the last poll, and the waiting ones checked again; in
    /// `ready` mode, every open issue in a ready state, which includes every
    /// waiting issue still worth waiting for.
    private func fetchCandidates(client: LinearClient) async throws -> [LinearIssue] {
        switch workspace.selection {
        case .ready:
            log("Polling issues in \(workspace.readyStates.map(\.rawValue).joined(separator: ", "))")
            return try await client.fetchReadyIssues(states: workspace.readyStates, teamIds: workspace.teamIds)
        case .new:
            let lastPoll = await daemon.lastPollTimestamp(workspace: workspace.name)
            if lastPoll == .distantPast {
                log("First poll: only issues created from now on start agents")
            } else {
                log("Polling since \(ISO8601DateFormatter().string(from: lastPoll))")
            }
            return try await Self.newCandidates(
                lastPoll: lastPoll,
                waiting: await daemon.waitingIssueIds(workspace: workspace.name),
                created: { try await client.fetchNewIssues(since: $0, teamIds: workspace.teamIds) },
                byIds: { try await client.fetchCandidates(ids: $0) }
            )
        }
    }

    /// The `new` mode candidates: issues created since `lastPoll`, then the
    /// `waiting` ones not among them. A workspace's first poll, with no last
    /// poll, fetches no created issues rather than every open one, so only
    /// issues created after it start.
    static func newCandidates(
        lastPoll: Date, waiting: Set<LinearIssue.ID>,
        created: (Date) async throws -> [LinearIssue], byIds: ([LinearIssue.ID]) async throws -> [LinearIssue]
    ) async throws -> [LinearIssue] {
        let fresh = lastPoll == .distantPast ? [] : try await created(lastPoll)
        let rest = waiting.subtracting(fresh.map(\.id))
        guard !rest.isEmpty else { return fresh }
        return try await fresh + byIds(rest.sorted())
    }

    /// Pauses GitHub work when `error` is a rate limit, and says whether it was.
    private func pausedForRateLimit(_ error: Error, repoPath: String) async -> Bool {
        guard GitHubRateLimit.isRateLimit(error) else { return false }
        await daemon.pauseGitHub(until: GitHubRateLimit.resetDate(repoPath: repoPath))
        return true
    }

    /// Queues the repository's open GitHub issues that you opened since GitHub
    /// polling began, or that you commented `/superlinear-do` on. A failure is
    /// logged and leaves Linear's work to go on.
    private func pollGitHubIssues() async {
        let repoPath = NSString(string: workspace.repoPath).expandingTildeInPath
        let client = GitHubIssueClient()
        let since = await daemon.gitHubIssuesSince(workspace: workspace.name)
        let requested: [GitHubIssue]
        do {
            let login = try await daemon.viewerLogin(repoPath: repoPath)
            requested = try await client.openIssues(repoPath: repoPath).filter {
                $0.isRequested(by: login, openedSince: since)
            }
        } catch {
            if await pausedForRateLimit(error, repoPath: repoPath) { return }
            await logOnce("Could not list GitHub issues: \(error)")
            return
        }
        let newIssues = await daemon.filterUnprocessed(requested, workspace: workspace.name)
        if !newIssues.isEmpty {
            log("Found \(newIssues.count) new GitHub issue(s)")
        }
        // Oldest first, as Linear's are.
        for issue in newIssues.sorted(by: { $0.number < $1.number }) {
            await daemon.enqueueAgent(for: issue, workspace: workspace)
        }
    }

    /// Links and completes started issues that no run or merge watch follows,
    /// such as work done by hand or by agents from before a state reset. Their
    /// worktrees are left alone, since they may hold work of your own.
    private func sweepStartedIssues(client: LinearClient, listing: PullRequestListing) async {
        let issues: [LinearIssueStatus]
        let pullRequests: [PullRequest]
        do {
            issues = try await client.fetchStartedIssues(teamIds: workspace.teamIds)
            guard !issues.isEmpty else { return }
            pullRequests = try await listing.allPullRequests()
        } catch {
            if await pausedForRateLimit(error, repoPath: listing.repoPath) { return }
            await logOnce("Could not check started issues' pull requests: \(error)")
            return
        }

        let tracked = await daemon.trackedIssueIds(workspace: workspace.name)
        await requeueStoppedAtUsageLimit(issues: issues, pullRequests: pullRequests, tracked: tracked, repoPath: listing.repoPath)
        await recordEndedWithoutPullRequest(issues: issues, pullRequests: pullRequests, tracked: tracked)
        for item in StartedIssueSweep.plan(issues: issues, pullRequests: pullRequests, excluding: tracked) {
            await link(item.pullRequests, issueId: item.issue.id, identifier: item.issue.identifier, client: client)
            guard let merged = item.merged else { continue }
            do {
                if try await client.completeIssue(id: item.issue.id) {
                    log("Marked \(item.issue.identifier) done in Linear; its pull request merged: \(merged.url)")
                    await daemon.recordActivity(
                        ActivityEvent(time: Date(), kind: .issueCompleted, identifier: item.issue.identifier, detail: merged.url),
                        workspace: workspace.name)
                }
                await daemon.forgetLinkedPullRequests(issueId: item.issue.id, workspace: workspace.name)
            } catch {
                await logOnce("Could not mark \(item.issue.identifier) done in Linear: \(error)")
            }
        }
    }

    /// Queues again the started issues whose agents the Claude usage limit
    /// stopped before the daemon could pause them, each in its worktree's
    /// latest Claude session when it has one.
    private func requeueStoppedAtUsageLimit(
        issues: [LinearIssueStatus], pullRequests: [PullRequest], tracked: Set<String>, repoPath: String
    ) async {
        let runner = AgentRunner()
        let now = Date()
        let stopped = StartedIssueSweep.stoppedAtUsageLimit(
            issues: issues, pullRequests: pullRequests,
            processed: await daemon.processedIssueIds(workspace: workspace.name),
            tracked: Set(tracked.map(LinearIssue.ID.init(rawValue:)))
        ) { runner.usageLimitHit(identifier: $0, now: now) != nil }
        for issue in stopped {
            guard await daemon.claimUsageLimitRecovery(
                issueId: LinearIssue.ID(rawValue: issue.id), logModified: runner.agentLogModified(identifier: issue.identifier))
            else { continue }
            let session = FollowUpFile.worktree(branch: issue.branchName, repoPath: repoPath)
                .flatMap(runner.latestClaudeSession(inWorktree:))
            await daemon.requeueStoppedAtUsageLimit(issue, sessionId: session, workspace: workspace)
        }
    }

    /// Records the started issues whose last agent ended without a pull
    /// request, and not at the usage limit, before the daemon recorded such
    /// issues itself, so the owner's comments on them start an agent. Their
    /// comments count from when they were started.
    private func recordEndedWithoutPullRequest(issues: [LinearIssueStatus], pullRequests: [PullRequest], tracked: Set<String>) async {
        let runner = AgentRunner()
        let now = Date()
        let ended = StartedIssueSweep.endedWithoutPullRequest(
            issues: issues, pullRequests: pullRequests,
            processed: await daemon.processedIssueIds(workspace: workspace.name),
            tracked: Set(tracked.map(LinearIssue.ID.init(rawValue:))).union(await daemon.endedAgentIds(workspace: workspace.name))
        ) { runner.usageLimitHit(identifier: $0, now: now) != nil }
        let client = LinearClient(apiKey: workspace.apiKey)
        for issue in ended {
            await daemon.recordEndedAgent(
                EndedAgent(
                    issueId: LinearIssue.ID(rawValue: issue.id), identifier: issue.identifier, branchName: issue.branchName,
                    startedAt: issue.startedAt),
                workspace: workspace.name)
            await addNeedsHuman(to: LinearIssue.ID(rawValue: issue.id), identifier: issue.identifier, client: client)
        }
    }

    /// Puts the workspace's first `humanLabels` label on an issue whose agent
    /// ended without a pull request, so Linear shows that it waits for you.
    /// A failure is logged; the issue is not labeled again later.
    private func addNeedsHuman(to issueId: LinearIssue.ID, identifier: LinearIssue.Identifier, client: LinearClient) async {
        do {
            let issue = try await client.editableIssue(id: issueId)
            guard let label = NeedsHumanLabel.toAdd(labels: issue.labels, humanLabels: workspace.humanLabels) else { return }
            _ = try await client.addLabel(issueId: issueId, labelId: try await client.labelId(named: label, teamId: issue.teamId))
            log("  Labeled \(identifier) \"\(label)\" in Linear: it waits for you")
        } catch {
            log("  Could not label \(identifier) in Linear: \(error)")
        }
    }

    /// Takes superlinear's own human label off an issue that a new agent was
    /// queued for, as it no longer waits for you.
    private func removeNeedsHuman(from issueId: LinearIssue.ID, client: LinearClient) async {
        do {
            let issue = try await client.editableIssue(id: issueId)
            guard let label = NeedsHumanLabel.toRemove(labels: issue.labels, humanLabels: workspace.humanLabels) else { return }
            _ = try await client.removeLabel(issueId: issueId, labelId: try await client.labelId(named: label, teamId: issue.teamId))
            log("  Removed \"\(label)\" from \(issue.identifier) in Linear: a new agent works on it")
        } catch {
            log("  Could not remove the human label from issue \(issueId.rawValue) in Linear: \(error)")
        }
    }

    /// Logs a problem the first time it happens, rather than every poll.
    private func logOnce(_ message: String) async {
        if await daemon.firstReport("[\(workspace.name)] \(message)") {
            log(message + " (logged once)")
        }
    }

    /// Links the pull requests of agents still running, which open them well
    /// before they end, as they go on to watch CI. One that merged while its
    /// agent runs completes the issue at once, rather than when the agent
    /// ends; the merge watch after the agent removes the worktree.
    private func linkRunningAgentsPullRequests(client: LinearClient, listing: PullRequestListing) async {
        // GitHub links a pull request to the issue it closes, and closes the
        // issue when the pull request merges, by itself.
        let runs = await daemon.launchedRuns(workspace: workspace.name).filter { $0.gitHubIssue == nil }
        guard !runs.isEmpty else { return }
        let all: [PullRequest]
        do {
            all = try await listing.allPullRequests()
        } catch {
            // Retried next poll; the merge watch logs other failures.
            _ = await pausedForRateLimit(error, repoPath: listing.repoPath)
            return
        }
        for run in runs {
            // Most running agents have no pull request yet.
            let pullRequests = all.filter { $0.headRefName == run.branchName }
            await link(pullRequests, issueId: run.issueId, identifier: run.identifier, client: client)
            if case .merged(let merged) = MergeStatus.of(pullRequests) {
                await completeMergedWhileRunning(run, pullRequest: merged, client: client)
            }
        }
    }

    /// Marks the issue done in Linear, once per daemon run. A failure is
    /// left to the merge watch after the agent, which tries each poll.
    private func completeMergedWhileRunning(_ run: AgentRun, pullRequest: PullRequest, client: LinearClient) async {
        guard await daemon.firstReport("[\(workspace.name)] merged while running: \(run.issueId) \(pullRequest.url)") else { return }
        do {
            guard try await client.completeIssue(id: run.issueId) else { return }
            log("\(run.identifier) merged in \(pullRequest.url) while its agent runs; marked it done in Linear")
            await daemon.recordActivity(
                ActivityEvent(time: Date(), kind: .issueCompleted, identifier: run.identifier, detail: pullRequest.url),
                workspace: workspace.name)
        } catch {
            log("Could not mark \(run.identifier) done in Linear after its merge in \(pullRequest.url); "
                + "trying again when its agent ends: \(error)")
        }
    }

    /// Attaches each pull request not yet linked to the issue in Linear.
    private func link(_ pullRequests: [PullRequest], issueId: String, identifier: LinearIssue.Identifier, client: LinearClient) async {
        let linked = await daemon.linkedPullRequests(issueId: issueId, workspace: workspace.name)
        for pullRequest in pullRequests where !linked.contains(pullRequest.url) {
            do {
                try await client.linkURL(
                    issueId: issueId, url: pullRequest.url, title: "Pull request #\(pullRequest.number)"
                )
                await daemon.recordLinkedPullRequest(pullRequest.url, issueId: issueId, workspace: workspace.name)
                log("Linked \(pullRequest.url) to \(identifier) in Linear")
            } catch {
                // Linear refuses to attach a URL the issue already has, as one
                // linked before the daemon kept records, or by hand.
                if let attached = try? await client.attachmentURLs(issueId: issueId), attached.contains(pullRequest.url) {
                    await daemon.recordLinkedPullRequest(pullRequest.url, issueId: issueId, workspace: workspace.name)
                    continue
                }
                // Not recorded, so the next poll tries again.
                await logOnce("Could not link \(pullRequest.url) to \(identifier) in Linear: \(error)")
            }
        }
    }

    /// Looks up the pull request of each issue whose agent has ended. A merged
    /// one completes the issue in Linear and removes its worktree; a closed
    /// one, or none at all, ends the watch. An open one with new reviews from
    /// the signed-in GitHub user gets an agent to address them; failing that,
    /// one that conflicts with its base branch gets an agent to merge it in.
    /// The owner's new comments in Linear on an issue with an open pull
    /// request queue a review agent too, which also reads the reviews.
    private func checkPullRequests(client: LinearClient, listing: PullRequestListing, comments: CommentTriage.Plan?) async {
        let checker = PullRequestChecker()
        let repoPath = listing.repoPath
        // With automatic merges, the open pull requests no agent is busy
        // with, for the merge queue after the loop. A listing that fails
        // returns before it, as the queue needs every candidate.
        var mergeCandidates: [AutoMerge.Candidate] = []
        for pending in await daemon.pendingMerges(workspace: workspace.name) {
            let pullRequests: [PullRequest]
            do {
                pullRequests = try await listing.pullRequests(branch: pending.branchName)
            } catch {
                if await pausedForRateLimit(error, repoPath: repoPath) { return }
                // The listing is shared, so every other watch would fail the same way.
                log("Could not list pull requests to check \(pending.identifier) and the other watches: \(error)")
                return
            }
            // Before the merge check, which may end the watch.
            if pending.gitHubIssue == nil {
                await link(pullRequests, issueId: pending.issueId, identifier: pending.identifier, client: client)
            }
            let status = MergeStatus.of(pullRequests)

            switch status {
            case .open:
                // A stacked pull request first follows the one below it. One
                // that was just restacked, or handed to a conflict agent, is
                // not checked for conflicts this poll: GitHub's state is of
                // before the push.
                var pending = pending
                if pending.stack != nil, let pullRequest = pullRequests.first(where: { $0.state == .open }) {
                    switch await keepStacked(&pending, pullRequest: pullRequest, listing: listing) {
                    case .unchanged: break
                    case .pushed, .conflicted: continue
                    }
                }
                // One agent at a time on a branch: conflicts wait for the
                // review agent to end.
                // A conflict run waits too when the reviews could not be checked,
                // as the watch after it would count them as addressed.
                guard await checkReviews(
                    of: pending, pullRequests: pullRequests, linear: comments?.reviews[pending.issueId], repoPath: repoPath) == .none
                else { continue }
                await checkConflicts(of: pending, pullRequests: pullRequests, listing: listing)
                if workspace.autoMerge, let pullRequest = pullRequests.first(where: { $0.state == .open }) {
                    mergeCandidates.append(AutoMerge.Candidate(pending: pending, pullRequest: pullRequest))
                }
                continue
            case .merged(let pr):
                log("\(pending.identifier) merged in \(pr.url)")
                do {
                    if let number = pending.gitHubIssue {
                        if try await GitHubIssueClient().completeIssue(number: number, repoPath: repoPath) {
                            log("  Closed GitHub issue #\(number)")
                            await daemon.recordActivity(
                                ActivityEvent(time: Date(), kind: .issueCompleted, identifier: pending.identifier, detail: pr.url),
                                workspace: workspace.name)
                        }
                    } else if try await client.completeIssue(id: pending.issueId) {
                        log("  Marked \(pending.identifier) done in Linear")
                        await daemon.recordActivity(
                            ActivityEvent(time: Date(), kind: .issueCompleted, identifier: pending.identifier, detail: pr.url),
                            workspace: workspace.name)
                    }
                } catch {
                    // Leave it pending so the next poll tries again.
                    log("  Could not mark \(pending.identifier) done: \(error)")
                    continue
                }
                await proposeAddedTodos(of: pr, pending: pending, client: client, repoPath: repoPath)
                let workLog = AgentRunner().workLog(identifier: pending.identifier)
                do {
                    try await checker.finishWorktree(branch: pending.branchName, repoPath: repoPath, logFile: workLog)
                    log("  Removed the worktree for \(pending.branchName)")
                } catch {
                    log("  Could not remove the worktree for \(pending.branchName): \(error)")
                }
            case .closed(let pr):
                log("\(pending.identifier)'s pull request was closed without merging: \(pr.url)")
            case .missing:
                log("\(pending.identifier)'s agent ended without opening a pull request")
                // One the usage limit stopped is resumed instead.
                if AgentRunner().usageLimitHit(identifier: pending.identifier, now: Date()) == nil {
                    await daemon.recordEndedAgent(
                        EndedAgent(
                            issueId: LinearIssue.ID(rawValue: pending.issueId), identifier: pending.identifier,
                            branchName: pending.branchName, startedAt: pending.reviewsHandledThrough),
                        workspace: workspace.name)
                    // A GitHub issue has no Linear issue to label.
                    if pending.gitHubIssue == nil {
                        await addNeedsHuman(
                            to: LinearIssue.ID(rawValue: pending.issueId), identifier: pending.identifier, client: client)
                    }
                }
            }
            await daemon.stopAwaitingMerge(issueId: pending.issueId, workspace: workspace.name)
        }
        if workspace.autoMerge { await advanceMergeQueue(mergeCandidates, listing: listing) }
    }

    private enum StackOutcome {
        /// Nothing was pushed to the branch.
        case unchanged
        /// The base was merged in and pushed.
        case pushed
        /// The base conflicts; a conflict agent is queued.
        case conflicted
    }

    /// Keeps a stacked pull request current with the one below it: merges
    /// the lower branch in when it moved, follows the lower pull request's
    /// merge to the next base, and makes the upper pull request a draft
    /// when the lower one was closed without a merge. Never rebases.
    private func keepStacked(
        _ pending: inout PendingMerge, pullRequest: PullRequest, listing: PullRequestListing
    ) async -> StackOutcome {
        guard let stack = pending.stack else { return .unchanged }
        let repoPath = listing.repoPath
        let lower: [PullRequest]
        do {
            lower = try await listing.pullRequests(branch: stack.branch.rawValue)
        } catch {
            _ = await pausedForRateLimit(error, repoPath: repoPath)
            return .unchanged
        }
        let defaultBranch = GitBranch.Name(rawValue: Git.defaultBranch(in: repoPath) ?? "main")
        let lowerHead = await listing.remoteHead(of: stack.branch.rawValue).map { GitCommit.SHA(rawValue: $0) }
        let action = Stacking.action(
            for: stack, pullRequest: pullRequest, lower: lower, lowerHead: lowerHead, defaultBranch: defaultBranch)
        let checker = listing.checker
        switch action {
        case .none:
            return .unchanged
        case .restack:
            log("\(stack.identifier)'s branch \(stack.branch) moved; merging it into \(pending.identifier)'s \(pullRequest.url)")
            return await mergeBase(stack.branch, into: &pending, stack: stack, pullRequest: pullRequest, listing: listing)
        case .lowerMerged(let base, let retarget):
            log("\(stack.identifier)'s pull request merged; \(pending.identifier)'s \(pullRequest.url) now targets \(base)")
            if retarget {
                do {
                    try await checker.retarget(number: pullRequest.number, base: base.rawValue, repoPath: repoPath)
                } catch {
                    if await pausedForRateLimit(error, repoPath: repoPath) { return .unchanged }
                    await logOnce("Could not retarget \(pullRequest.url) to \(base): \(error)")
                    return .unchanged
                }
            }
            // The next pull request down, or none on the default branch.
            var next: StackBase?
            if base != defaultBranch, let below = await daemon.pendingMerge(branch: base.rawValue, workspace: workspace.name),
               let lowerPullRequest = try? await listing.pullRequests(branch: base.rawValue).first(where: { $0.state == .open }) {
                next = StackBase(
                    identifier: below.identifier, branch: base, number: lowerPullRequest.number, url: lowerPullRequest.url,
                    depth: below.stackDepth, baseHead: nil, drafted: stack.drafted)
            }
            if stack.drafted == true, next?.drafted != true {
                await setDraft(false, of: pullRequest, identifier: pending.identifier, repoPath: repoPath)
            }
            return await mergeBase(base, into: &pending, stack: next, pullRequest: pullRequest, listing: listing)
        case .lowerClosed:
            log("\(stack.identifier)'s pull request \(stack.url) was closed without a merge; "
                + "\(pending.identifier)'s \(pullRequest.url) becomes a draft for you to decide on")
            guard await setDraft(true, of: pullRequest, identifier: pending.identifier, repoPath: repoPath) else { return .unchanged }
            var updated = stack
            updated.drafted = true
            pending.stack = updated
            await daemon.updateStack(updated, issueId: pending.issueId, workspace: workspace.name)
            await daemon.recordActivity(
                ActivityEvent(time: Date(), kind: .stackBaseClosed, identifier: pending.identifier, detail: pullRequest.url),
                workspace: workspace.name)
            return .unchanged
        case .lowerReopened:
            log("\(stack.identifier)'s pull request \(stack.url) is open again; \(pending.identifier)'s \(pullRequest.url) leaves draft")
            guard await setDraft(false, of: pullRequest, identifier: pending.identifier, repoPath: repoPath) else { return .unchanged }
            var updated = stack
            updated.drafted = nil
            pending.stack = updated
            await daemon.updateStack(updated, issueId: pending.issueId, workspace: workspace.name)
            return .unchanged
        }
    }

    @discardableResult
    private func setDraft(_ draft: Bool, of pullRequest: PullRequest, identifier: LinearIssue.Identifier, repoPath: String) async -> Bool {
        do {
            try await PullRequestChecker().setDraft(draft, number: pullRequest.number, repoPath: repoPath)
            return true
        } catch {
            if await pausedForRateLimit(error, repoPath: repoPath) { return false }
            await logOnce("Could not \(draft ? "make \(pullRequest.url) a draft" : "mark \(pullRequest.url) ready for review"): \(error)")
            return false
        }
    }

    /// Merges `origin/<base>` into the issue's branch in its worktree, with a
    /// merge commit, and pushes. Records `stack` as what the pull request is
    /// on afterwards, with the base's head once merged in. A conflict goes
    /// to a conflict agent, as with any base.
    private func mergeBase(
        _ base: GitBranch.Name, into pending: inout PendingMerge, stack: StackBase?, pullRequest: PullRequest, listing: PullRequestListing
    ) async -> StackOutcome {
        let repoPath = listing.repoPath
        guard let worktree = FollowUpFile.worktree(branch: pending.branchName, repoPath: repoPath) else {
            await logOnce("Could not merge \(base) into \(pending.identifier)'s branch: its worktree is gone")
            return .unchanged
        }
        let outcome: Stacking.MergeOutcome
        do {
            outcome = try Stacking.mergeBase(base, into: pending.branchName, worktree: worktree)
        } catch {
            await logOnce("Could not merge \(base) into \(pending.identifier)'s branch: \(error)")
            return .unchanged
        }
        func record(_ stack: StackBase?, baseHead: GitCommit.SHA?) async {
            var stack = stack
            stack?.baseHead = baseHead
            pending.stack = stack
            await daemon.updateStack(stack, issueId: pending.issueId, workspace: workspace.name)
        }
        switch outcome {
        case .merged(let head, let baseHead):
            log("  Merged \(base) into \(pending.branchName) and pushed \(head.short)")
            await listing.forgetRemoteHead(of: pending.branchName)
            await record(stack, baseHead: baseHead)
            await daemon.recordActivity(
                ActivityEvent(time: Date(), kind: .restacked, identifier: pending.identifier, detail: "\(base) into \(pullRequest.url)"),
                workspace: workspace.name)
            return .pushed
        case .upToDate(let baseHead):
            await record(stack, baseHead: baseHead)
            return .unchanged
        case .conflicted:
            guard let head = pullRequest.headRefOid, let baseHead = await listing.remoteHead(of: base.rawValue) else { return .unchanged }
            let attempt = ConflictAttempt(head: head, base: baseHead)
            // The watch after the agent keeps following the same base, which
            // the agent merges in; the base's head is taken as merged, so
            // that one that keeps conflicting is not retried each poll.
            await record(stack, baseHead: GitCommit.SHA(rawValue: baseHead))
            guard attempt != pending.conflictAttempt else {
                await logOnce("\(pending.identifier)'s branch still conflicts with \(base) after an agent tried; "
                    + "waiting for either branch to move: \(pullRequest.url)")
                return .conflicted
            }
            log("  \(base) conflicts with \(pending.branchName); queuing an agent to resolve it")
            await daemon.enqueueConflictResolution(
                of: pending, pullRequest: pullRequest, baseBranch: base.rawValue, attempt: attempt, workspace: workspace)
            return .conflicted
        }
    }

    /// Queues an agent for the open pull request when `gh`'s own user has
    /// reviewed it, or commented in its conversation, since the issue's last
    /// agent started, or when the owner commented on the issue in Linear:
    /// `linear`. One agent takes them all.
    private func checkReviews(
        of pending: PendingMerge, pullRequests: [PullRequest], linear: CommentTriage.Comments?, repoPath: String
    ) async -> ReviewCheck {
        guard let pullRequest = pullRequests.first(where: { $0.state == .open }) else { return .none }
        // A watch from before reviews were followed counts from the pull
        // request's head commit. Looked up once, before looking at reviews, so
        // its baseline is the head the pull request has now.
        var lastCommit: Date?
        if pending.reviewsHandledThrough == nil, let sha = pullRequest.headRefOid {
            do {
                lastCommit = try await PullRequestChecker().commitDate(sha: sha, repoPath: repoPath)
            } catch {
                if await pausedForRateLimit(error, repoPath: repoPath) { return .failed }
                // Rather than the present, which would pass over its reviews.
                log("Could not find when \(pending.identifier)'s head commit was made, retrying next poll: \(error)")
                return .failed
            }
        }
        let handledThrough = await daemon.reviewsHandledThrough(
            pending, lastCommit: lastCommit, workspace: workspace.name)
        let reviews = pullRequest.reviews ?? []
        let comments = pullRequest.comments ?? []
        guard !reviews.isEmpty || !comments.isEmpty else {
            guard let linear else { return .none }
            log("\(pending.identifier) has \(linear.fresh.count) new comment(s) from the owner in Linear")
            await daemon.enqueueReview(of: pending, pullRequest: pullRequest, workspace: workspace, comments: linear)
            return .queued
        }
        let login: String
        do {
            login = try await daemon.viewerLogin(repoPath: repoPath)
        } catch {
            if await pausedForRateLimit(error, repoPath: repoPath) { return .failed }
            await logOnce("Could not find the GitHub user whose reviews and comments to address: \(error)")
            return .failed
        }
        // A daemon from before the Claude pause took the reviews of an agent
        // that the usage limit stopped as addressed. One more agent reads them.
        let runner = AgentRunner()
        let logModified = runner.agentLogModified(identifier: pending.identifier)
        if runner.usageLimitHit(identifier: pending.identifier, now: Date()) != nil,
           PullRequestReview.stoppedAtUsageLimit(reviews, by: login, logWrittenAt: logModified),
           await daemon.claimUsageLimitRecovery(issueId: LinearIssue.ID(rawValue: pending.issueId), logModified: logModified) {
            log("\(pending.identifier)'s last agent stopped at the Claude usage limit; queuing its reviews on \(pullRequest.url) again")
            await daemon.enqueueReview(of: pending, pullRequest: pullRequest, workspace: workspace, comments: linear)
            return .queued
        }
        let unaddressed = PullRequestFeedback.unaddressed(
            reviews: reviews, comments: comments, by: login, after: handledThrough)
        guard !unaddressed.isEmpty || linear != nil else { return .none }
        let reviewCount = unaddressed.filter { $0.kind == .review }.count
        var found = "\(reviewCount) new review(s) and \(unaddressed.count - reviewCount) new comment(s) from \(login) on \(pullRequest.url)"
        if let linear { found += ", and \(linear.fresh.count) new comment(s) from the owner in Linear" }
        log("\(pending.identifier) has \(found)")
        await daemon.enqueueReview(
            of: pending, pullRequest: pullRequest, feedback: unaddressed.isEmpty ? nil : unaddressed, workspace: workspace,
            comments: linear)
        return .queued
    }

    /// Queues an agent to merge the base branch into the open pull request's
    /// branch when GitHub finds they conflict, unless the issue's last agent
    /// already tried with the same heads.
    private func checkConflicts(of pending: PendingMerge, pullRequests: [PullRequest], listing: PullRequestListing) async {
        guard let pullRequest = pullRequests.first(where: { $0.state == .open }), pullRequest.conflicts,
              let head = pullRequest.headRefOid, let base = pullRequest.baseRefName
        else { return }
        // GitHub's base commit for the pull request is the one at its last
        // push, so the base branch's head comes from git.
        guard let baseHead = await listing.remoteHead(of: base) else {
            await logOnce("Could not fetch \(base) to check \(pending.identifier)'s conflicts with it")
            return
        }
        let attempt = ConflictAttempt(head: head, base: baseHead)
        guard attempt != pending.conflictAttempt else {
            await logOnce(
                "\(pending.identifier)'s pull request still conflicts with \(base) after an agent tried to resolve it; "
                    + "waiting for either branch to move: \(pullRequest.url)")
            return
        }
        log("\(pending.identifier)'s pull request conflicts with \(base): \(pullRequest.url)")
        await daemon.enqueueConflictResolution(
            of: pending, pullRequest: pullRequest, baseBranch: base, attempt: attempt, workspace: workspace)
    }

    /// Moves the merge queue on by one step: waits while the pull request
    /// whose turn it is waits for CI, or else brings the next ready one up to
    /// date with the default branch, or merges it when it is. One pull
    /// request at a time, so each merges only after CI passed on it with
    /// everything merged before it. The next poll finds a merge and
    /// completes the issue.
    private func advanceMergeQueue(_ candidates: [AutoMerge.Candidate], listing: PullRequestListing) async {
        let defaultBranch = Git.defaultBranch(in: listing.repoPath) ?? "main"
        let turn = await daemon.autoMergeTurn(workspace: workspace.name)
        let plan = AutoMerge.plan(turn: turn, candidates: candidates, defaultBranch: defaultBranch)
        if let failing = plan.fixCI, let head = failing.pullRequest.headRefOid {
            log("CI fails on \(failing.pending.identifier)'s \(failing.pullRequest.url) after \(defaultBranch) was merged into it; "
                + "queuing an agent to fix it, and the next pull request takes the turn")
            await daemon.enqueueCIFix(
                of: failing.pending, pullRequest: failing.pullRequest, baseBranch: defaultBranch, head: head, workspace: workspace)
        }
        switch plan.step {
        case .wait:
            return
        case .idle:
            await daemon.recordAutoMergeTurn(nil, workspace: workspace.name)
        case .advance(let ready):
            for candidate in ready {
                let next = AutoMerge.Turn(issueId: candidate.pending.issueId, number: candidate.pullRequest.number)
                switch await takeTurn(candidate, defaultBranch: defaultBranch, listing: listing) {
                case .skipped:
                    continue
                case .updated(let head):
                    var updated = next
                    updated.updatedHead = head
                    await daemon.recordAutoMergeTurn(updated, workspace: workspace.name)
                case .waiting:
                    // A refused merge keeps what the turn knew of the update.
                    var kept = next
                    if turn?.issueId == next.issueId, turn?.number == next.number { kept.updatedHead = turn?.updatedHead }
                    await daemon.recordAutoMergeTurn(kept, workspace: workspace.name)
                case .done:
                    await daemon.recordAutoMergeTurn(nil, workspace: workspace.name)
                }
                return
            }
            await daemon.recordAutoMergeTurn(nil, workspace: workspace.name)
        }
    }

    private enum TurnOutcome {
        /// The daemon could not go ahead with this one; the next may.
        case skipped
        /// It keeps the turn: brought up to date, pushed to `head`, and
        /// waiting for CI.
        case updated(head: String)
        /// It keeps the turn: its merge was refused, and is tried again next
        /// poll.
        case waiting
        /// It merged, or went to a conflict agent: the turn passes on.
        case done
    }

    /// Merges the pull request when its branch holds the default branch;
    /// otherwise merges the default branch into it, with a merge commit,
    /// and pushes, for CI to run on the two together. A conflict goes to a
    /// conflict agent.
    private func takeTurn(_ candidate: AutoMerge.Candidate, defaultBranch: String, listing: PullRequestListing) async -> TurnOutcome {
        let pending = candidate.pending
        let pullRequest = candidate.pullRequest
        let repoPath = listing.repoPath
        guard case .merge(let head) = AutoMerge.decision(for: pullRequest, defaultBranch: defaultBranch) else { return .skipped }
        guard let worktree = FollowUpFile.worktree(branch: pending.branchName, repoPath: repoPath) else {
            await logOnce("Cannot merge \(pending.identifier)'s \(pullRequest.url): its worktree is gone")
            return .skipped
        }
        // The up-to-date check and the merge must be of the commit CI passed on.
        guard Git.run(["rev-parse", "HEAD"], in: worktree) == head else {
            await logOnce("Cannot merge \(pending.identifier)'s \(pullRequest.url): its worktree is not at the pull request's head \(head.prefix(7))")
            return .skipped
        }
        let outcome: Stacking.MergeOutcome
        do {
            outcome = try Stacking.mergeBase(GitBranch.Name(rawValue: defaultBranch), into: pending.branchName, worktree: worktree)
        } catch {
            await logOnce("Could not bring \(pending.identifier)'s \(pullRequest.url) up to date with \(defaultBranch): \(error)")
            return .skipped
        }
        switch outcome {
        case .upToDate:
            do {
                try await PullRequestChecker().merge(number: pullRequest.number, head: head, repoPath: repoPath)
            } catch {
                if await pausedForRateLimit(error, repoPath: repoPath) { return .waiting }
                await logOnce("Could not merge \(pending.identifier)'s \(pullRequest.url): \(error)")
                return .waiting
            }
            log("Merged \(pending.identifier)'s \(pullRequest.url) at \(head.prefix(7))")
            await daemon.recordActivity(
                ActivityEvent(time: Date(), kind: .autoMerged, identifier: pending.identifier, detail: pullRequest.url),
                workspace: workspace.name)
            return .done
        case .merged(let newHead, _):
            log("Merged \(defaultBranch) into \(pending.identifier)'s \(pullRequest.url) and pushed \(newHead.short); "
                + "it merges once CI passes")
            await listing.forgetRemoteHead(of: pending.branchName)
            await daemon.recordActivity(
                ActivityEvent(time: Date(), kind: .updatedForMerge, identifier: pending.identifier, detail: pullRequest.url),
                workspace: workspace.name)
            return .updated(head: newHead.rawValue)
        case .conflicted:
            guard let baseHead = await listing.remoteHead(of: defaultBranch) else { return .skipped }
            let attempt = ConflictAttempt(head: head, base: baseHead)
            guard attempt != pending.conflictAttempt else {
                await logOnce("\(pending.identifier)'s \(pullRequest.url) still conflicts with \(defaultBranch) after an agent tried; "
                    + "waiting for either branch to move")
                return .skipped
            }
            log("\(defaultBranch) conflicts with \(pending.identifier)'s \(pullRequest.url); queuing an agent to resolve it before the merge")
            await daemon.enqueueConflictResolution(
                of: pending, pullRequest: pullRequest, baseBranch: defaultBranch, attempt: attempt, workspace: workspace)
            return .done
        }
    }

    private enum ReviewCheck {
        /// An agent is queued to address new reviews or comments.
        case queued
        /// No review or comment needs an agent.
        case none
        /// The reviews could not be checked; tried again next poll.
        case failed
    }

    private func log(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        print("[\(timestamp)] [\(workspace.name)] \(message)")
    }
}
