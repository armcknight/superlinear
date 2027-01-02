import Foundation
import Testing
@testable import superlinear

@Suite("Dashboard")
struct DashboardTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ id: String, pid: Int32? = nil, queued: TimeInterval = 0) -> AgentRun {
        AgentRun(
            issueId: .init(rawValue: id), identifier: .init(rawValue: id), branchName: "b", sessionId: "s", pid: pid,
            processStartedAt: pid.map { _ in now.addingTimeInterval(-60) }, queuedAt: now.addingTimeInterval(queued))
    }

    private func cards(
        _ state: WorkspaceState, issues: [LinearIssue.Identifier: Dashboard.IssueInfo] = [:], release: DashboardRelease? = nil
    ) -> [Dashboard.Card] {
        Dashboard.cards(state, issues: issues, release: release) { pid, _ in pid == 1 }
    }

    private func pending(_ id: String, stack: StackBase? = nil) -> PendingMerge {
        PendingMerge(
            issueId: .init(rawValue: id), identifier: .init(rawValue: id), branchName: "b",
            reviewsHandledThrough: nil, conflictAttempt: nil, stack: stack)
    }

    @Test("A run is running, queued or interrupted, with the work it does")
    func runs() {
        var state = WorkspaceState()
        state.inFlight["SL-1"] = run("SL-1", pid: 1)
        state.inFlight["SL-1"]?.review = ReviewRequest(number: 4, url: "https://github.com/o/r/pull/4")
        state.inFlight["SL-2"] = run("SL-2", queued: 20)
        state.inFlight["SL-3"] = run("SL-3", pid: 2, queued: 10)
        state.inFlight["SL-4"] = run("SL-4", queued: 30)
        state.inFlight["SL-4"]?.usageLimited = true
        let cards = cards(state)
        #expect(cards.filter { $0.stage == .running }.map(\.status) == ["Addressing review"])
        #expect(cards.first { $0.stage == .running }?.pullRequestURL == "https://github.com/o/r/pull/4")
        #expect(cards.first { $0.stage == .running }?.since == now.addingTimeInterval(-60))
        let queued = cards.filter { $0.stage == .queued }
        #expect(queued.map(\.identifier) == ["SL-4", "SL-3", "SL-2"])
        #expect(queued.map(\.status) == ["Stopped at the Claude usage limit", "Interrupted", "Queued"])
    }

    @Test("Waiting issues say what they wait for")
    func waiting() {
        var state = WorkspaceState()
        state.blocked["SL-1"] = WaitingIssue(identifier: "SL-1", title: "One", blockers: ["SL-8", "SL-9"])
        state.needsHuman["SL-2"] = WaitingIssue(identifier: "SL-2", title: "Two", labels: ["Spike"])
        state.endedAgents["SL-3"] = EndedAgent(issueId: "SL-3", identifier: "SL-3", branchName: "b", startedAt: nil)
        let cards = cards(state, issues: ["SL-3": .init(title: "Three", url: "https://linear.app/3")])
        #expect(cards.allSatisfy { $0.stage == .waiting })
        #expect(cards.map(\.title) == ["Two", "Three", "One"])
        #expect(cards.map(\.detail) == ["Labeled Spike", nil, "By SL-8, SL-9"])
        #expect(cards[1].issueURL == "https://linear.app/3")
    }

    @Test("An issue awaiting its merge links its pull request, and goes back to waiting when its stack's base closed")
    func merging() {
        var stack = StackBase(identifier: "SL-9", branch: "base", number: 9, url: "u", depth: 1, baseHead: nil, drafted: nil)
        var state = WorkspaceState()
        state.pendingMerges["SL-1"] = pending("SL-1")
        state.linkedPullRequests["SL-1"] = ["https://github.com/o/r/pull/1"]
        state.pendingMerges["SL-2"] = pending("SL-2", stack: stack)
        stack.drafted = true
        state.pendingMerges["SL-3"] = pending("SL-3", stack: stack)
        let cards = cards(state)
        #expect(cards.map(\.stage) == [.merging, .merging, .waiting])
        #expect(cards.map(\.status) == ["Awaiting merge", "Looking for its pull request", "Blocked"])
        #expect(cards[0].pullRequestURL == "https://github.com/o/r/pull/1")
        #expect(cards[1].detail == "Stacked on SL-9, #9")
    }

    private func completed(_ id: String, hoursAgo: Double, pullRequest: Int? = nil) -> ActivityEvent {
        ActivityEvent(
            time: now.addingTimeInterval(-hoursAgo * 3600), kind: .issueCompleted, identifier: .init(rawValue: id),
            detail: pullRequest.map { "https://github.com/o/r/pull/\($0)" })
    }

    @Test("Completed issues show until a version has them, unless an agent is back on them")
    func done() {
        var state = WorkspaceState()
        state.activity = [
            completed("SL-1", hoursAgo: 900), completed("SL-2", hoursAgo: 50, pullRequest: 2), completed("SL-3", hoursAgo: 47, pullRequest: 3),
            completed("SL-4", hoursAgo: 46, pullRequest: 4), completed("SL-5", hoursAgo: 1),
            ActivityEvent(time: now, kind: .agentFinished, identifier: "SL-6", detail: nil), completed("SL-7", hoursAgo: 1),
        ]
        state.inFlight["SL-7"] = run("SL-7", pid: 1)
        // SL-2 merged to the default branch before the tag of another branch,
        // and SL-3 was recorded as done only after the tag that has it.
        let release = DashboardRelease(version: "1.0.0", date: now.addingTimeInterval(-48 * 3600), released: [3], unreleased: [2])
        func done(_ release: DashboardRelease?) -> [LinearIssue.Identifier] {
            cards(state, release: release).filter { $0.stage == .done }.map(\.identifier)
        }
        #expect(done(release) == ["SL-5", "SL-4", "SL-2"])
        #expect(done(nil) == ["SL-5", "SL-4", "SL-3", "SL-2", "SL-1"])
        #expect(cards(state).filter { $0.identifier == "SL-7" }.map(\.stage) == [.running])
    }

    @Test("Version tags, and not those that move with each release", arguments: [
        ("1.2.0", true), ("v1.2.0", true), ("1.0.0-RC11+44", true), ("PippinCore-2.2.0", true), ("1.2", true),
        ("v4", false), ("4", false), ("nightly", false), ("before-rewrite-2", false),
    ])
    func versionTags(tag: String, isVersion: Bool) {
        #expect(DashboardRelease.isVersion(tag) == isVersion)
    }

    @Test("A merge's subject names its pull request, and not those its title mentions")
    func mergeSubjects() {
        let subjects = """
            feat: a (#12)
            Revert "feat: a (#12)" (#13)
            Merge pull request #14 from o/b
            fix #15 in (#16) again
            """
        #expect(DashboardRelease.pullRequests(subjects: subjects) == [12, 13, 14])
    }

    @Test("A release made elsewhere is fetched, with what merged before and since")
    func releaseFromGit() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "superlinear-release-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let (origin, clone) = ("\(root)/origin", "\(root)/clone")
        func git(_ arguments: String..., in path: String) throws {
            try #require(Git.run(["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments, in: path) != nil)
        }
        func commit(_ subject: String) throws { try git("commit", "-q", "--allow-empty", "-m", subject, in: origin) }
        try git("init", "-q", "-b", "main", origin, in: root)
        try commit("one (#1)")
        try git("clone", "-q", origin, clone, in: root)
        #expect(DashboardRelease.read(repoPath: clone) == nil)

        try git("-c", "tag.gpgsign=false", "tag", "1.0.0", in: origin)
        try commit("two (#2)")
        try git("-c", "tag.gpgsign=false", "tag", "v2", in: origin)
        DashboardRelease.fetch(repoPath: clone)
        let release = try #require(DashboardRelease.read(repoPath: clone))
        #expect(release.version == "1.0.0")
        #expect(release.released == [1])
        #expect(release.unreleased == [2])
    }

    @Test("A clone is read again after 30 seconds, and fetched every five minutes")
    func releaseCache() async throws {
        let (reads, countRead) = AsyncStream<String>.makeStream()
        let (fetches, countFetch) = AsyncStream<String>.makeStream()
        let release = DashboardRelease(version: "1.0.0", date: now)
        let releases = DashboardReleases(
            read: { countRead.yield($0); return $0 == "/a" ? release : nil }, fetch: { countFetch.yield($0) })
        let json = #"{"workspaces":[{"name":"a","apiKey":"k","repoPath":"/a"},{"name":"b","apiKey":"k","repoPath":"/b"}]}"#
        let workspaces = try Config.decoded(from: Data(json.utf8)).workspaces
        for seconds in [0.0, 5, 31, 301] {
            #expect(await releases.current(workspaces, now: now.addingTimeInterval(seconds)) == ["a": release])
        }
        countRead.finish()
        #expect(await reads.reduce(into: 0) { count, _ in count += 1 } == 6)
        var fetched: [String] = []
        for await path in fetches {
            fetched.append(path)
            if fetched.count == 4 { break }
        }
        #expect(fetched.sorted() == ["/a", "/a", "/b", "/b"])
    }

    @Test("Every configured workspace has a pipeline, in config order when none is more automated, and the planning job shows only while it runs")
    func pipelines() throws {
        var state = State()
        for (name, pid) in [("a", Int32(1)), ("b", 2)] {
            state.startPlanning(PlanningRun(sessionId: "s", startedAt: now, worktreePath: "/w", pid: pid, processStartedAt: now), workspace: name)
        }
        state.workspaces["gone"] = WorkspaceState()
        let dashboard = Dashboard.build(
            state: state, workspaces: ["new", "b", "a"], maxConcurrentAgents: 3, daemon: .init(running: false), now: now
        ) { pid, _ in pid == 1 }
        #expect(dashboard.pipelines.map(\.name) == ["new", "b", "a"])
        #expect(dashboard.pipelines.map(\.planningSince) == [nil, nil, now])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(Dashboard.self, from: dashboard.encoded()) == dashboard)
    }

    @Test("An issue's title is asked for once, and again after a minute when it did not come")
    func issueCache() async throws {
        actor Calls {
            var asked: [[LinearIssue.Identifier]] = []
            func add(_ identifiers: [LinearIssue.Identifier]) { asked.append(identifiers) }
        }
        let calls = Calls()
        let issues = DashboardIssues { _, identifiers in
            await calls.add(identifiers)
            return identifiers.contains("SL-1") ? ["SL-1": .init(title: "One", url: nil)] : [:]
        }
        let workspace = try Config.decoded(from: Data(#"{"workspaces":[{"name":"w","apiKey":"k","repoPath":"/r"}]}"#.utf8)).workspaces[0]
        await issues.load(["SL-1", "SL-2"], workspace: workspace, now: now)
        await issues.load(["SL-1", "SL-2"], workspace: workspace, now: now.addingTimeInterval(5))
        await issues.load(["SL-1", "SL-2"], workspace: workspace, now: now.addingTimeInterval(61))
        #expect(await calls.asked == [["SL-1", "SL-2"], ["SL-2"]])
        #expect(await issues.known["w"]?["SL-1"]?.title == "One")
    }

    private func automations(_ settings: String = "") throws -> [DashboardAutomation] {
        let json = #"{"workspaces":[{"name":"w","apiKey":"k","repoPath":"/r"\#(settings)}]}"#
        return DashboardAutomation.list(for: try Config.decoded(from: Data(json.utf8)).workspaces[0])
    }

    @Test("A workspace shows the automations its config turns on, and not the relations that are on by default")
    func automationKinds() throws {
        #expect(try automations().map(\.kind) == [.newIssues, .stacking])
        #expect(try automations(#","stacking":false"#).map(\.kind) == [.newIssues])
        #expect(try automations(#","maxStackDepth":1"#).map(\.kind) == [.newIssues])
        let all = try automations(#"""
            ,"selection":"ready","readyStates":["unstarted","backlog"],"githubIssues":true,"planning":{"enabled":true},
            "autonomy":{"createIssue":"auto","promoteIssue":"auto","mergePullRequest":"auto","editIssue":"auto","changeSpec":"auto"}
            """#)
        #expect(all.map(\.kind) == DashboardAutomation.Kind.allCases.filter { $0 != .newIssues })
        #expect(all.first?.detail.hasSuffix("unstarted, backlog") == true)
        #expect(all.last?.detail == "Applied with no review: issue edits, spec changes")
    }

    @Test("An automation that moves issues names the stage it leads to, and the page's data leaves out the rest's")
    func automationStages() throws {
        let all = try automations(#"""
            ,"githubIssues":true,"planning":{"enabled":true},
            "autonomy":{"createIssue":"auto","promoteIssue":"auto","mergePullRequest":"auto","editIssue":"auto"}
            """#)
        func kinds(_ stage: Dashboard.Stage?) -> [DashboardAutomation.Kind] { all.filter { $0.stage == stage }.map(\.kind) }
        #expect(kinds(.queued) == [.newIssues, .githubIssues, .stacking, .promoteIssues])
        #expect(kinds(.done) == [.autoMerge])
        #expect(kinds(nil) == [.planning, .createIssues, .otherChanges])
        // The page takes an absent stage, not null, as outside the pipeline.
        let planning = try #require(all.first { $0.kind == .planning })
        #expect(!String(decoding: try JSONEncoder().encode(planning), as: UTF8.self).contains("stage"))
    }

    @Test("A pipeline has its own workspace's automations and release")
    func pipelineAutomations() throws {
        let on = try automations()
        let dashboard = Dashboard.build(
            state: State(), workspaces: ["a", "b"], maxConcurrentAgents: 3, daemon: .init(running: false),
            automations: ["b": on], releases: ["b": DashboardRelease(version: "1.0.0", date: now)], now: now)
        #expect(dashboard.pipelines.first { $0.name == "a" }?.automations == [])
        #expect(dashboard.pipelines.first { $0.name == "b" }?.automations == on)
        #expect(dashboard.pipelines.map(\.name) == ["b", "a"])
        #expect(dashboard.pipelines.map(\.release) == ["1.0.0", nil])
    }

    @Test("The most automated workspaces come first, and those with as many automations stay in config order")
    func pipelineOrder() throws {
        let some = try automations(#","selection":"ready","planning":{"enabled":true}"#)
        let most = try automations(#"""
            ,"planning":{"enabled":true},
            "autonomy":{"createIssue":"auto","promoteIssue":"auto","mergePullRequest":"auto"}
            """#)
        let dashboard = Dashboard.build(
            state: State(), workspaces: ["none", "some1", "most1", "some2", "most2"], maxConcurrentAgents: 3,
            daemon: .init(running: false), automations: ["some1": some, "some2": some, "most1": most, "most2": most], now: now)
        #expect(dashboard.pipelines.map(\.name) == ["most1", "most2", "some1", "some2", "none"])
    }

    @Test("The page has an icon for each automation", arguments: DashboardAutomation.Kind.allCases)
    func automationIcons(kind: DashboardAutomation.Kind) {
        #expect(DashboardPage.html.contains("  \(kind.rawValue): \"M"))
    }

    // MARK: Server

    private let server = DashboardServer(port: 7337, settings: .init(path: "/nonexistent", key: "k")) { Data("{}".utf8) }

    private func status(_ request: String, host: String? = "127.0.0.1:7337") async -> String {
        await server.respond(to: request + (host.map { "\r\nHost: \($0)" } ?? "")).status
    }

    @Test("The server serves the page and its data, and nothing else")
    func routes() async {
        #expect(await server.respond(to: "GET / HTTP/1.1\r\nHost: localhost:7337").body == Data(DashboardPage.html.utf8))
        #expect(await server.respond(to: "GET /api/dashboard?x=1 HTTP/1.1\r\nhost: localhost:7337").body == Data("{}".utf8))
        #expect(await status("GET /config.json HTTP/1.1") == "404 Not Found")
        #expect(await status("POST / HTTP/1.1") == "405 Method Not Allowed")
        #expect(await status("nonsense") == "400 Bad Request")
        #expect(await status("") == "400 Bad Request")
    }

    @Test("A request addressed to another host is refused, as from a site that rebinds its name to this Mac")
    func otherHosts() async {
        #expect(await status("GET /api/dashboard HTTP/1.1", host: "evil.example:7337") == "403 Forbidden")
        #expect(await status("GET /api/dashboard HTTP/1.1", host: "127.0.0.1:80") == "403 Forbidden")
        #expect(await status("GET /api/dashboard HTTP/1.1", host: nil) == "403 Forbidden")
    }

    @Test("Data that cannot be read is an error, not an empty dashboard")
    func snapshotError() async {
        let server = DashboardServer(port: 7337, settings: .init(path: "/nonexistent", key: "k")) { throw LinearClientError.invalidResponse }
        #expect(await server.respond(to: "GET /api/dashboard HTTP/1.1\r\nHost: localhost:7337").status == "500 Internal Server Error")
    }

    @Test("A response to HEAD gives the length without the body")
    func head() {
        let text = String(decoding: DashboardServer.Response(status: "200 OK", text: "hello").encoded(omittingBody: true), as: UTF8.self)
        #expect(text.contains("Content-Length: 5\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
    }

    @Test("The command's options")
    func arguments() {
        #expect(Command.parse(["dashboard"]) == .dashboard(configPath: nil, port: 7337, open: false))
        #expect(Command.parse(["dashboard", "--port", "80", "--open", "--config", "/c.json"])
            == .dashboard(configPath: "/c.json", port: 80, open: true))
        for port in ["0", "70000", "x"] {
            #expect(Command.parse(["dashboard", "--port", port]) == .invalid("--port needs a number from 1 to 65535"))
        }
        #expect(Command.parse(["dashboard", "--json"]) == .invalid("unknown option for dashboard: --json"))
    }
}
