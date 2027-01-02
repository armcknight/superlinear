import Foundation

/// What a repository has released, from the version tags in its clone: tags,
/// as not every project makes GitHub releases.
struct DashboardRelease: Sendable, Equatable {
    /// The newest version's tag.
    var version: String
    var date: Date
    /// The pull requests whose merges are in a version.
    var released: Set<Int> = []
    /// The pull requests merged into the default branch since.
    var unreleased: Set<Int> = []

    /// Whether the work completed by `event` waits for a release. The merge
    /// decides when the clone has it: the daemon records an issue as done a
    /// little after the merge, which can be after a release that has it.
    func awaits(_ event: ActivityEvent) -> Bool {
        if let number = event.detail?.firstMatch(of: /\/pull\/([0-9]+)/).flatMap({ Int($0.output.1) }) {
            if unreleased.contains(number) { return true }
            if released.contains(number) { return false }
        }
        return event.time > date
    }

    /// Whether `tag` names a version, such as `1.2.0`, `v1.2.0`,
    /// `1.0.0-RC2+3` or `Library-1.2.0`. A tag such as `v4`, which moves to
    /// each new version, does not.
    static func isVersion(_ tag: String) -> Bool {
        tag.wholeMatch(of: /(?:[A-Za-z][\w.]*[-\/@])?v?[0-9]+\.[0-9]+(?:\.[0-9]+)*(?:[-+].*)?/) != nil
    }

    /// The pull requests named by the subjects of their merges: `Title (#12)`
    /// for a squash, `Merge pull request #12 from …` for a merge commit.
    static func pullRequests(subjects: String) -> Set<Int> {
        Set(subjects.split(separator: "\n").compactMap { subject in
            (subject.firstMatch(of: /\(#([0-9]+)\)$/) ?? subject.prefixMatch(of: /Merge pull request #([0-9]+)\b/))
                .flatMap { Int($0.output.1) }
        })
    }

    /// The release as the clone has it now, or nil when it has no version tag.
    static func read(repoPath: String) -> DashboardRelease? {
        // Newest first. `creatordate` is the commit's date for a lightweight tag.
        guard let list = Git.run(
            ["for-each-ref", "--sort=-creatordate", "--format=%(creatordate:unix) %(refname:strip=2)", "refs/tags"], in: repoPath)
        else { return nil }
        let tags = list.split(separator: "\n").compactMap { line -> (date: Date, name: String)? in
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2, let seconds = TimeInterval(fields[0]), isVersion(String(fields[1])) else { return nil }
            return (Date(timeIntervalSince1970: seconds), String(fields[1]))
        }
        guard let newest = tags.first else { return nil }
        var release = DashboardRelease(version: newest.name, date: newest.date)
        let refs = tags.map { "refs/tags/\($0.name)" }
        release.released = Git.run(["log", "--format=%s"] + refs + ["--"], in: repoPath).map(pullRequests) ?? []
        if let branch = PlanningGit.defaultBranch(repoPath: repoPath) {
            let head = PlanningGit.ref(of: branch, repoPath: repoPath)
            release.unreleased = Git.run(["log", "--format=%s", head, "--not"] + refs + ["--"], in: repoPath).map(pullRequests) ?? []
        }
        return release
    }

    /// Brings the clone's default branch up to date, with the new tags on it,
    /// as for a release made elsewhere. Git leaves the tags it has alone.
    static func fetch(repoPath: String) {
        guard let branch = PlanningGit.defaultBranch(repoPath: repoPath) else { return }
        // Git brings new tags only when the refspec names where the branch goes.
        let result = Git.result(
            ["fetch", "--quiet", "--no-write-fetch-head", "origin", "+refs/heads/\(branch):refs/remotes/origin/\(branch)"], in: repoPath)
        if result.status != 0 { print("[superlinear] Could not fetch the tags of \(repoPath): \(result.output)") }
    }
}

/// The releases of the workspaces' repositories, read again now and then
/// rather than at each refresh of the page.
actor DashboardReleases {
    /// How long a read of the clone serves.
    static let readInterval: TimeInterval = 30
    /// How long between fetches, which the page never waits for.
    static let fetchInterval: TimeInterval = 5 * 60

    private let read: @Sendable (String) -> DashboardRelease?
    private let fetch: @Sendable (String) -> Void
    private var known: [String: (release: DashboardRelease?, readAt: Date)] = [:]
    private var fetchedAt: [String: Date] = [:]

    init(
        read: @escaping @Sendable (String) -> DashboardRelease? = DashboardRelease.read,
        fetch: @escaping @Sendable (String) -> Void = DashboardRelease.fetch
    ) {
        self.read = read
        self.fetch = fetch
    }

    /// The release of each workspace that has one, by the workspace's name.
    func current(_ workspaces: [WorkspaceConfig], now: Date = Date()) async -> [String: DashboardRelease] {
        let paths = Dictionary(
            workspaces.map { ($0.name, NSString(string: $0.repoPath).expandingTildeInPath) }, uniquingKeysWith: { first, _ in first })
        let stale = Set(paths.values).filter { path in
            known[path].map { now.timeIntervalSince($0.readAt) >= Self.readInterval } ?? true
        }
        await withTaskGroup(of: (String, DashboardRelease?).self) { group in
            for path in stale { group.addTask { [read] in (path, read(path)) } }
            for await (path, release) in group { known[path] = (release, now) }
        }
        let due = Set(paths.values).filter { path in
            fetchedAt[path].map { now.timeIntervalSince($0) >= Self.fetchInterval } ?? true
        }
        for path in due { fetchedAt[path] = now }
        if !due.isEmpty {
            // One at a time, in one thread: a fetch can take long.
            Task.detached(priority: .background) { [fetch] in
                for path in due.sorted() { fetch(path) }
            }
        }
        return paths.compactMapValues { known[$0]?.release }
    }
}
