import Foundation

/// Which issues a workspace starts agents for.
enum IssueSelection: String, Codable, Sendable {
    /// Issues created since the last poll, in the backlog or unstarted.
    case new
    /// Every open issue in one of the workspace's `readyStates`, whenever
    /// it was created, most important first.
    case ready
}

struct WorkspaceConfig: Decodable, Sendable {
    static let defaultReadyStates: [LinearStateType] = [.unstarted]
    static let defaultHumanLabels = ["Needs human", "Spike"]
    static let defaultPollIntervalSeconds = 60
    static let defaultProposalExpiryDays = 7
    static let defaultMaxStackDepth: StackBase.Depth = 3

    let name: String
    let apiKey: String
    let repoPath: String
    let teamIds: [LinearTeam.ID]
    let pollIntervalSeconds: Int
    let selection: IssueSelection
    /// Linear state types that mean "build this" in `ready` mode.
    let readyStates: [LinearStateType]
    /// Labels that keep an issue for a person: no agent starts on it. Teams
    /// name their own labels, so these are names, matched in any case.
    let humanLabels: [String]
    /// Whether to work on the repository's GitHub issues too: those you open,
    /// and those you comment `/superlinear-do` on.
    let githubIssues: Bool
    /// The trust level of each kind of proposal.
    let autonomy: Autonomy
    /// Days after which a pending proposal expires, counted from when it was
    /// put in Linear.
    let proposalExpiryDays: Int
    /// Planning settings.
    let planning: PlanningConfig
    /// Whether an issue whose one unmerged blocker has an open pull request
    /// starts on top of that pull request's branch.
    let stacking: Bool
    /// How many pull requests a stack may hold, the bottom one included.
    let maxStackDepth: StackBase.Depth
    /// Whether the daemon merges the pull requests its agents open, once
    /// CI passes and they merge cleanly, with no review.
    var autoMerge: Bool { autonomy.mergePullRequest == .auto }
    /// The state types an issue created with `createIssue` at `auto` goes
    /// into, the first one its team has: a state an agent starts from, so
    /// the work goes on with no one to move it.
    var autoCreatedIssueStates: [LinearStateType] {
        switch selection {
        case .new: [.unstarted]
        case .ready: readyStates
        }
    }

    /// In the order the documentation lists them.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, apiKey, repoPath, teamIds, pollIntervalSeconds, githubIssues, selection, readyStates, humanLabels
        case autonomy, proposalExpiryDays, planning, stacking, maxStackDepth
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        apiKey = try container.decode(String.self, forKey: .apiKey)
        repoPath = try container.decode(String.self, forKey: .repoPath)
        teamIds = try container.decodeIfPresent([LinearTeam.ID].self, forKey: .teamIds) ?? []
        pollIntervalSeconds = try container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds)
            ?? Self.defaultPollIntervalSeconds
        selection = try container.decodeIfPresent(IssueSelection.self, forKey: .selection) ?? .new
        // A state type Linear has not got, such as a typo, would make no
        // issue ready, rather than failing as other config errors do.
        let readyStateNames = try container.decodeIfPresent([String].self, forKey: .readyStates)
        let readyStates = readyStateNames.map { $0.compactMap(LinearStateType.parse) } ?? Self.defaultReadyStates
        if let readyStateNames, readyStates.count != readyStateNames.count {
            throw DecodingError.dataCorruptedError(
                forKey: .readyStates, in: container,
                debugDescription: "readyStates takes Linear state types: \(LinearStateType.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        self.readyStates = readyStates
        humanLabels = try container.decodeIfPresent([String].self, forKey: .humanLabels) ?? Self.defaultHumanLabels
        githubIssues = try container.decodeIfPresent(Bool.self, forKey: .githubIssues) ?? false
        // A misspelt kind would otherwise leave its default in force unseen.
        var overrides: [ProposalKind: TrustLevel] = [:]
        var mergePullRequest = TrustLevel.review
        for (key, level) in try container.decodeIfPresent([String: TrustLevel].self, forKey: .autonomy) ?? [:] {
            if key == Autonomy.mergePullRequestKey {
                // Pull requests are opened either way; only who merges them is
                // a choice.
                guard level != .never else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .autonomy, in: container,
                        debugDescription: "\(Autonomy.mergePullRequestKey) takes \"auto\" or \"review\", not \"never\"")
                }
                mergePullRequest = level
                continue
            }
            guard let kind = ProposalKind(rawValue: key) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .autonomy, in: container,
                    debugDescription: "Unknown proposal kind \"\(key)\". Known kinds: "
                        + (ProposalKind.allCases.map(\.rawValue) + [Autonomy.mergePullRequestKey]).joined(separator: ", ")
                )
            }
            overrides[kind] = level
        }
        autonomy = Autonomy(overrides: overrides, mergePullRequest: mergePullRequest)
        let expiry = try container.decodeIfPresent(Int.self, forKey: .proposalExpiryDays) ?? Self.defaultProposalExpiryDays
        proposalExpiryDays = max(1, expiry)
        planning = try container.decodeIfPresent(PlanningConfig.self, forKey: .planning) ?? PlanningConfig()
        stacking = try container.decodeIfPresent(Bool.self, forKey: .stacking) ?? true
        let depth = try container.decodeIfPresent(StackBase.Depth.self, forKey: .maxStackDepth) ?? Self.defaultMaxStackDepth
        maxStackDepth = max(1, depth)
    }

    /// The Linear state types an issue may be in for an agent to start on it.
    var startableStates: Set<LinearStateType> {
        switch selection {
        case .new: [.backlog, .unstarted]
        case .ready: Set(readyStates)
        }
    }
}

/// A workspace's `planning` settings.
struct PlanningConfig: Decodable, Sendable, Equatable {
    /// Whether the planning job runs.
    var enabled = false
    /// The Linear document holding the project's spec, which the planning
    /// job reads and may propose changes to.
    var specDocumentURL: String?

    init(enabled: Bool = false, specDocumentURL: String? = nil) {
        self.enabled = enabled
        self.specDocumentURL = specDocumentURL
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, specDocumentURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        specDocumentURL = try container.decodeIfPresent(String.self, forKey: .specDocumentURL)
    }

    /// The document's ID as Linear's API takes it: the slug at the end of its
    /// URL, as in `https://linear.app/team/document/spec-0123abcd`.
    var specDocumentId: LinearDocument.ID? {
        guard let url = specDocumentURL.flatMap(URL.init(string:)) else { return nil }
        let last = url.lastPathComponent
        guard let slug = last.split(separator: "-").last, !slug.isEmpty, last != "/" else { return nil }
        return LinearDocument.ID(rawValue: String(slug))
    }
}

struct Config: Decodable, Sendable {
    static let defaultMaxConcurrentAgents = 3

    let workspaces: [WorkspaceConfig]
    /// Agents allowed to run at once, across all workspaces. Further issues
    /// wait in a queue and start, oldest first, as running agents finish.
    let maxConcurrentAgents: Int

    enum CodingKeys: String, CodingKey {
        case workspaces, maxConcurrentAgents
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspaces = try container.decode([WorkspaceConfig].self, forKey: .workspaces)
        let max = try container.decodeIfPresent(Int.self, forKey: .maxConcurrentAgents)
            ?? Self.defaultMaxConcurrentAgents
        maxConcurrentAgents = Swift.max(1, max)
    }

    static var defaultPath: String { "\(Paths.home)/.config/superlinear/config.json" }

    static func load(from path: String? = nil) throws -> Config {
        let data = try Data(contentsOf: URL(fileURLWithPath: path ?? defaultPath))
        return try decoded(from: data)
    }

    static func decoded(from data: Data) throws -> Config {
        try JSONDecoder().decode(Config.self, from: data)
    }
}
