import AppKit
import Foundation

/// What the web dashboard shows: the daemon, the pauses, and a pipeline for
/// each configured workspace. It comes from the state file and the clones' tags,
/// so a page that refreshes every few seconds costs no GitHub or Linear request.
struct Dashboard: Codable, Sendable, Equatable {
    struct Daemon: Codable, Sendable, Equatable {
        var running: Bool
        var version: String?
        var pid: Int32?
        var startedAt: Date?
    }

    /// A column of the pipeline, in the order an issue goes through them.
    enum Stage: String, Codable, Sendable, CaseIterable {
        /// Something other than a free slot holds it back.
        case waiting
        /// Waiting for a free agent slot.
        case queued
        /// An agent works on it now.
        case running
        /// Its agent ended, and its pull request awaits its merge.
        case merging
        /// Completed, and not in a released version yet.
        case done
    }

    /// How much a card needs the owner's attention.
    enum Tone: String, Codable, Sendable {
        case neutral, active, warning, good
    }

    struct Card: Codable, Sendable, Equatable {
        var identifier: LinearIssue.Identifier
        var title: String?
        var stage: Stage
        var status: String
        var tone: Tone
        var detail: String? = nil
        /// When the card's stage began, where the state file says.
        var since: Date? = nil
        var branch: GitBranch.Name? = nil
        var issueURL: String? = nil
        var pullRequestURL: String? = nil
    }

    struct Pipeline: Codable, Sendable, Equatable {
        var name: String
        /// What the workspace does without the owner.
        var automations: [DashboardAutomation] = []
        /// The tag of the repository's newest version, if it has one.
        var release: String? = nil
        var cards: [Card]
        /// When the planning job that runs now started.
        var planningSince: Date? = nil
        var lastPollAt: Date? = nil
        var pollError: String? = nil
    }

    var generatedAt: Date
    var daemon: Daemon
    var maxConcurrentAgents: Int
    /// The active pauses, one line each.
    var notices: [String]
    /// The most automated workspaces first.
    var pipelines: [Pipeline]

    /// An issue's title and address, from Linear or GitHub: the state file
    /// has neither for most issues.
    struct IssueInfo: Sendable, Equatable {
        var title: String
        var url: String?
    }

    static func build(
        state: State, workspaces: [String], maxConcurrentAgents: Int, daemon: Daemon,
        issues: [String: [LinearIssue.Identifier: IssueInfo]] = [:],
        automations: [String: [DashboardAutomation]] = [:], releases: [String: DashboardRelease] = [:], now: Date,
        isRunning: (Int32?, Date?) -> Bool = { AgentRunner.isRunning(pid: $0, startedAt: $1) }
    ) -> Dashboard {
        Dashboard(
            generatedAt: now, daemon: daemon, maxConcurrentAgents: maxConcurrentAgents,
            notices: StatusCommand.pauseLines(state: state, workspaces: workspaces, now: now),
            pipelines: mostAutomatedFirst(workspaces, automations: automations).map { name in
                let workspace = state.workspaces[name] ?? WorkspaceState()
                let planning = workspace.planningRun.flatMap { isRunning($0.pid, $0.processStartedAt) ? $0.startedAt : nil }
                return Pipeline(
                    name: name, automations: automations[name] ?? [], release: releases[name]?.version,
                    cards: cards(workspace, issues: issues[name] ?? [:], release: releases[name], isRunning: isRunning),
                    planningSince: planning, lastPollAt: workspace.poll?.endedAt, pollError: workspace.poll?.error
                )
            }
        )
    }

    /// The workspaces by how many automations each has on, which is how many
    /// icons the page shows for it. Those with as many keep their order.
    private static func mostAutomatedFirst(_ workspaces: [String], automations: [String: [DashboardAutomation]]) -> [String] {
        // The standard library does not promise that its sort is stable.
        workspaces.enumerated().sorted { a, b in
            let (countA, countB) = (automations[a.element]?.count ?? 0, automations[b.element]?.count ?? 0)
            return countA == countB ? a.offset < b.offset : countA > countB
        }.map(\.element)
    }

    /// The workspace's cards, by stage. Each issue has one card, in the
    /// stage its latest record puts it in. With no `release`, every
    /// completed issue still waits for one.
    static func cards(
        _ state: WorkspaceState, issues: [LinearIssue.Identifier: IssueInfo], release: DashboardRelease?,
        isRunning: (Int32?, Date?) -> Bool
    ) -> [Card] {
        // In the order the daemon starts them: those the usage limit stopped
        // first, then the oldest.
        let runs = state.inFlight.values.sorted { a, b in
            let (limitedA, limitedB) = (a.usageLimited == true, b.usageLimited == true)
            if limitedA != limitedB { return limitedA }
            let (timeA, timeB) = (a.queuedAt ?? .distantPast, b.queuedAt ?? .distantPast)
            return timeA == timeB ? a.identifier.sortsBefore(b.identifier) : timeA < timeB
        }
        var cards = runs.map { run in
            card(run, running: isRunning(run.pid, run.processStartedAt), linked: state.linkedPullRequests[run.issueId]?.last)
        }
        cards += state.pendingMerges.values.sorted { $0.identifier.sortsBefore($1.identifier) }
            .map { card($0, linked: state.linkedPullRequests[$0.issueId]?.last) }
        cards += state.needsHuman.values.sorted { $0.identifier.sortsBefore($1.identifier) }.map { issue in
            Card(
                identifier: issue.identifier, title: issue.title, stage: .waiting, status: "Needs human", tone: .warning,
                detail: "Labeled " + issue.labels.joined(separator: ", "))
        }
        cards += state.endedAgents.values.sorted { $0.identifier.sortsBefore($1.identifier) }.map { ended in
            Card(
                identifier: ended.identifier, stage: .waiting, status: "Ended without a pull request", tone: .warning,
                branch: ended.branchName)
        }
        cards += state.blocked.values.sorted { $0.identifier.sortsBefore($1.identifier) }.map { issue in
            Card(
                identifier: issue.identifier, title: issue.title, stage: .waiting, status: "Blocked", tone: .neutral,
                detail: "By " + issue.blockers.map(\.rawValue).joined(separator: ", "))
        }
        cards += state.activity.reversed()
            .filter { $0.kind == .issueCompleted && release?.awaits($0) ?? true }
            .map { Card(identifier: $0.identifier, stage: .done, status: "Done", tone: .good, since: $0.time, pullRequestURL: $0.detail) }

        var seen: Set<LinearIssue.Identifier> = []
        return cards.filter { seen.insert($0.identifier).inserted }.map { card in
            var card = card
            if card.title?.isEmpty ?? true { card.title = issues[card.identifier]?.title }
            card.issueURL = issues[card.identifier]?.url
            return card
        }
    }

    private static func card(_ run: AgentRun, running: Bool, linked: String?) -> Card {
        let work = if run.review != nil {
            "Addressing review"
        } else if run.conflict != nil {
            "Resolving conflicts"
        } else if run.ciFailure != nil {
            "Fixing CI"
        } else if run.answersComments {
            "Acting on comments"
        } else {
            "Working on the issue"
        }
        var card = Card(
            identifier: run.identifier, stage: .running, status: work, tone: .active,
            detail: run.resumes > 0 ? "Attempt \(run.resumes + 1)" : nil,
            since: run.processStartedAt, branch: run.branchName,
            pullRequestURL: run.review?.url ?? run.conflict?.url ?? run.ciFailure?.url ?? linked
        )
        if running { return card }
        card.stage = .queued
        card.since = run.queuedAt
        if !run.isQueued {
            card.status = "Interrupted"
            card.tone = .warning
            card.detail = "\(work); resumes when the daemon next starts"
        } else if run.usageLimited == true {
            card.status = "Stopped at the Claude usage limit"
            card.tone = .warning
            card.detail = "\(work); resumes first when the pause ends"
        } else {
            card.status = "Queued"
            card.tone = .neutral
            card.detail = run.resumes > 0 ? "\(work), attempt \(run.resumes + 1)" : work
        }
        return card
    }

    private static func card(_ pending: PendingMerge, linked: String?) -> Card {
        var card = Card(
            identifier: pending.identifier, stage: .merging, status: "Awaiting merge", tone: .neutral,
            detail: pending.stack.map { "Stacked on \($0.identifier), #\($0.number)" },
            branch: pending.branchName, pullRequestURL: linked)
        if let stack = pending.stack, stack.drafted == true {
            // As `superlinear status` lists it.
            card.stage = .waiting
            card.status = "Blocked"
            card.tone = .warning
            card.detail = "#\(stack.number) below it was closed without a merge; decide what becomes of it"
        } else if linked == nil {
            card.status = "Looking for its pull request"
        }
        return card
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// The titles and addresses of the issues on the dashboard. Each is asked for
/// once and kept while the command runs. The page never waits for them: it
/// shows an issue without its title until they come.
actor DashboardIssues {
    typealias Fetch = @Sendable (WorkspaceConfig, [LinearIssue.Identifier]) async -> [LinearIssue.Identifier: Dashboard.IssueInfo]

    /// How long to wait before asking again for issues that did not come.
    static let retryInterval: TimeInterval = 60

    private let fetch: Fetch
    private(set) var known: [String: [LinearIssue.Identifier: Dashboard.IssueInfo]] = [:]
    private var askedAt: [String: [LinearIssue.Identifier: Date]] = [:]

    init(fetch: @escaping Fetch = DashboardIssues.fetchFromTrackers) { self.fetch = fetch }

    /// Asks for the issues not known yet, and not asked for lately.
    func load(_ identifiers: [LinearIssue.Identifier], workspace: WorkspaceConfig, now: Date = Date()) async {
        let name = workspace.name
        let missing = identifiers.filter { identifier in
            guard known[name]?[identifier] == nil else { return false }
            return askedAt[name]?[identifier].map { now.timeIntervalSince($0) >= Self.retryInterval } ?? true
        }
        guard !missing.isEmpty else { return }
        for identifier in missing { askedAt[name, default: [:]][identifier] = now }
        let found = await fetch(workspace, missing)
        known[name, default: [:]].merge(found) { _, new in new }
    }

    static let fetchFromTrackers: Fetch = { workspace, identifiers in
        var found: [LinearIssue.Identifier: Dashboard.IssueInfo] = [:]
        let gitHub = identifiers.filter { $0.rawValue.hasPrefix("GH-") }
        let linear = identifiers.filter { !$0.rawValue.hasPrefix("GH-") }
        do {
            for issue in try await LinearClient(apiKey: workspace.apiKey).fetchIssues(identifiers: linear) {
                found[issue.identifier] = .init(title: issue.title, url: issue.url)
            }
        } catch {
            print("[superlinear] Could not fetch the titles of \(workspace.name)'s issues from Linear: \(error)")
        }
        if !gitHub.isEmpty {
            do {
                let repoPath = NSString(string: workspace.repoPath).expandingTildeInPath
                for issue in try GitHubIssueClient.allIssues(in: repoPath).map(\.status) where gitHub.contains(issue.identifier) {
                    found[issue.identifier] = .init(title: issue.title, url: nil)
                }
            } catch {
                print("[superlinear] Could not list \(workspace.name)'s GitHub issues: \(error)")
            }
        }
        return found
    }
}

enum DashboardCommand {
    static let defaultPort: UInt16 = 7337

    /// The dashboard now. The config is read each time, so an edit shows
    /// without a restart of the command.
    static func current(configPath: String?, issues: DashboardIssues, releases: DashboardReleases) async throws -> Dashboard {
        let config = try Config.load(from: configPath)
        let status = DaemonStatus.read()
        let dashboard = Dashboard.build(
            state: State.load(), workspaces: config.workspaces.map(\.name),
            maxConcurrentAgents: config.maxConcurrentAgents,
            daemon: .init(
                running: status.running, version: status.info?.version,
                pid: status.info?.pid ?? status.lockPid, startedAt: status.info?.startedAt),
            issues: await issues.known,
            automations: Dictionary(
                config.workspaces.map { ($0.name, DashboardAutomation.list(for: $0)) }, uniquingKeysWith: { first, _ in first }),
            releases: await releases.current(config.workspaces),
            now: Date()
        )
        for pipeline in dashboard.pipelines where !pipeline.cards.isEmpty {
            guard let workspace = config.workspaces.first(where: { $0.name == pipeline.name }) else { continue }
            Task { await issues.load(pipeline.cards.map(\.identifier), workspace: workspace) }
        }
        return dashboard
    }

    /// Serves the dashboard until interrupted. Returns only when it cannot.
    static func run(configPath: String?, port: UInt16, open: Bool) async -> Int32 {
        do {
            _ = try Config.load(from: configPath)
        } catch {
            print("[superlinear] Failed to load config: \(error)")
            return 1
        }
        let issues = DashboardIssues()
        let releases = DashboardReleases()
        let settings = DashboardSettings(path: configPath ?? Config.defaultPath, key: DashboardSettings.makeKey())
        let server = DashboardServer(port: port, settings: settings) {
            try await current(configPath: configPath, issues: issues, releases: releases).encoded()
        }
        do {
            try await server.run {
                // A browser does not send the part after the #, which lets the
                // page read and change the settings.
                let url = "http://127.0.0.1:\(port)/#key=\(settings.key)"
                print("[superlinear] Dashboard at \(url) (Control-C to stop)")
                if open { openInBrowser(url) }
            }
        } catch {
            print("[superlinear] Could not serve the dashboard on port \(port): \(error.localizedDescription)")
            print("  Another program may use the port. Choose another with --port.")
        }
        return 1
    }

    /// Not with `/usr/bin/open`, whose arguments, and so the settings' key,
    /// other users of the Mac can list.
    private static func openInBrowser(_ url: String) {
        guard let url = URL(string: url), NSWorkspace.shared.open(url) else {
            print("[superlinear] Could not open the browser")
            return
        }
    }
}
