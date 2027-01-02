import CryptoKit
import Foundation

/// The config as the dashboard's settings page reads and saves it.
///
/// The page never gets an API key: a workspace is sent without its key, and a
/// save without one keeps the key in the file. Keys of the file that this
/// build does not know are kept.
struct DashboardSettings: Sendable {
    /// Why a save was refused, with nothing written.
    enum Refusal: Error, Equatable {
        /// The file is not the one the page read.
        case changed
        case invalid(String)
    }

    /// What the page sends to save.
    struct Edit: Codable {
        /// The `revision` the page read.
        var revision: String
        /// The whole config, in which a workspace has an `apiKey` only when
        /// that is new.
        var config: JSONValue
        /// For each workspace in `config`, its index in the file; nil for a
        /// new one. A name cannot say this, as the edit may change it.
        var sources: [Int?]
    }

    /// What the page reads.
    struct Form: Codable {
        struct Choices: Codable {
            var selection = [IssueSelection.new.rawValue, IssueSelection.ready.rawValue]
            var readyStates = LinearStateType.allCases.map(\.rawValue)
            var autonomy = DashboardSettings.autonomyKeys
            var levels = [TrustLevel.auto, .review, .never].map(\.rawValue)
        }

        var path: String
        var revision: String
        var config: JSONValue
        /// The values in force for the keys the config leaves out.
        var defaults: JSONValue
        var choices = Choices()
    }

    static let autonomyKeys = ProposalKind.allCases.map(\.rawValue) + [Autonomy.mergePullRequestKey]
    /// The values a workspace has when its config sets only what it must.
    static let workspaceDefaults: [String: JSONValue] = {
        let autonomy = ProposalKind.allCases.map { ($0.rawValue, Autonomy().level(for: $0)) }
            + [(Autonomy.mergePullRequestKey, Autonomy().mergePullRequest)]
        return [
            "teamIds": .array([]),
            "pollIntervalSeconds": .number(Double(WorkspaceConfig.defaultPollIntervalSeconds)),
            "githubIssues": .bool(false),
            "selection": .string(IssueSelection.new.rawValue),
            "readyStates": .array(WorkspaceConfig.defaultReadyStates.map { .string($0.rawValue) }),
            "humanLabels": .array(WorkspaceConfig.defaultHumanLabels.map(JSONValue.string)),
            "autonomy": .object(Dictionary(uniqueKeysWithValues: autonomy.map { ($0, .string($1.rawValue)) })),
            "proposalExpiryDays": .number(Double(WorkspaceConfig.defaultProposalExpiryDays)),
            "planning": .object(["enabled": .bool(PlanningConfig().enabled)]),
            "stacking": .bool(true),
            "maxStackDepth": .number(Double(WorkspaceConfig.defaultMaxStackDepth.rawValue)),
        ]
    }()

    /// Held from the check of the revision to the write, so that of two saves
    /// of the same revision only one is written.
    private static let lock = NSLock()

    let path: String
    /// What a request must carry to read or save the settings. The command
    /// makes one each time it starts. Other users of the Mac can reach the
    /// server, and the config says where agents run.
    let key: String

    /// 256 random bits. `UInt64.random` uses the system's secure generator.
    static func makeKey() -> String {
        (0..<4).map { _ in
            let digits = String(UInt64.random(in: .min ... .max), radix: 16)
            return String(repeating: "0", count: 16 - digits.count) + digits
        }.joined()
    }

    private static func revision(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func form() throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        // A file that does not load has values the form cannot show.
        do { _ = try Config.decoded(from: data) } catch { throw Refusal.invalid(Self.describe(error)) }
        guard case .object(var config) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw Refusal.invalid("the config is not an object")
        }
        config["workspaces"] = .array(Self.workspaces(config).map { workspace in
            var workspace = workspace
            workspace["apiKey"] = nil
            return .object(workspace)
        })
        return try JSONEncoder().encode(Form(
            path: path, revision: Self.revision(data), config: .object(config),
            defaults: .object([
                "maxConcurrentAgents": .number(Double(Config.defaultMaxConcurrentAgents)),
                "workspace": .object(Self.workspaceDefaults),
            ])))
    }

    /// Writes the edit in `body`, if the file is still the one the page read
    /// and the result is a config the daemon can use.
    func save(_ body: Data) throws {
        let edit: Edit
        do { edit = try JSONDecoder().decode(Edit.self, from: body) } catch { throw Refusal.invalid(Self.describe(error)) }
        try Self.lock.withLock {
            // A rename onto a symbolic link would replace the link.
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let current = try Data(contentsOf: url)
            guard Self.revision(current) == edit.revision else { throw Refusal.changed }
            let text = try Self.merged(edit, into: try JSONDecoder().decode(JSONValue.self, from: current)).configText
            try Self.write(Data((text + "\n").utf8), to: url)
        }
    }

    /// The edit's config with the API keys of the file's `current` one.
    private static func merged(_ edit: Edit, into current: JSONValue) throws -> JSONValue {
        guard case .object(var config) = edit.config, case .object(let file) = current else {
            throw Refusal.invalid("the config is not an object")
        }
        let before = workspaces(file)
        var after = workspaces(config)
        guard after.count == edit.sources.count else { throw Refusal.invalid("Each workspace needs a source.") }
        guard !after.isEmpty else { throw Refusal.invalid("At least one workspace is needed.") }
        for (index, source) in edit.sources.enumerated() {
            if let source, !before.indices.contains(source) { throw Refusal.invalid("unknown workspace \(source)") }
            if after[index]["apiKey"] == nil { after[index]["apiKey"] = source.flatMap { before[$0]["apiKey"] } }
        }
        config["workspaces"] = .array(after.map(JSONValue.object))

        // Before decoding, which raises a number under 1 to 1, and does not
        // say which number has a fraction.
        try check(config["maxConcurrentAgents"], name: "maxConcurrentAgents", in: 1...1000)
        for workspace in after {
            let name = workspace["name"]?.stringValue ?? ""
            try check(workspace["pollIntervalSeconds"], name: "\(name): pollIntervalSeconds", in: 1...86400)
            try check(workspace["proposalExpiryDays"], name: "\(name): proposalExpiryDays", in: 1...3650)
            try check(workspace["maxStackDepth"], name: "\(name): maxStackDepth", in: 1...1000)
        }

        let result = JSONValue.object(config)
        let decoded: Config
        do { decoded = try Config.decoded(from: JSONEncoder().encode(result)) } catch { throw Refusal.invalid(describe(error)) }
        var names = Set<String>()
        for (index, workspace) in decoded.workspaces.enumerated() {
            let raw = after[index]
            guard !workspace.name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw Refusal.invalid("Workspace \(index + 1) needs a name.")
            }
            // State is kept by name, so two workspaces would share it.
            guard names.insert(workspace.name).inserted else {
                throw Refusal.invalid("Two workspaces have the name \"\(workspace.name)\".")
            }
            func refuse(_ reason: String) -> Refusal { .invalid("\(workspace.name): \(reason)") }
            guard !workspace.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else { throw refuse("an API key is needed.") }
            // Only a path the edit sets: a disk that is not mounted now must
            // not stop an edit of something else.
            if edit.sources[index].flatMap({ before[$0]["repoPath"] }) != raw["repoPath"] {
                let repoPath = NSString(string: workspace.repoPath).expandingTildeInPath
                guard repoPath.hasPrefix("/"), FileManager.default.fileExists(atPath: "\(repoPath)/.git") else {
                    throw refuse("there is no Git repository at \(workspace.repoPath).")
                }
            }
            if workspace.selection == .ready, workspace.readyStates.isEmpty {
                throw refuse("select at least one ready state, or no issue is ever ready.")
            }
            if let url = workspace.planning.specDocumentURL,
               !url.hasPrefix("https://linear.app/") || workspace.planning.specDocumentId == nil {
                throw refuse("the spec document must be a https://linear.app/ URL.")
            }
        }
        return result
    }

    private static func check(_ value: JSONValue?, name: String, in range: ClosedRange<Double>) throws {
        guard case .number(let number) = value, !range.contains(number) || number != number.rounded() else { return }
        throw Refusal.invalid("\(name) must be a whole number from \(Int(range.lowerBound)) to \(Int(range.upperBound)).")
    }

    private static func workspaces(_ config: [String: JSONValue]) -> [[String: JSONValue]] {
        guard case .array(let workspaces) = config["workspaces"] else { return [] }
        return workspaces.map { if case .object(let workspace) = $0 { workspace } else { [:] } }
    }

    /// Replaces the file in one step, so the daemon never reads half of it,
    /// and with the file's own permissions from the start, as it holds keys.
    private static func write(_ data: Data, to url: URL) throws {
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] ?? 0o600
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: mode]),
              rename(temporary.path, url.path) == 0
        else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A decoding error in a line, with where in the config it is.
    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return "\(error)" }
        let (context, key): (DecodingError.Context, CodingKey?) = switch error {
        case .keyNotFound(let key, let context): (context, key)
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): (context, nil)
        @unknown default: (.init(codingPath: [], debugDescription: "\(error)"), nil)
        }
        let steps = (context.codingPath + [key].compactMap { $0 }).map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }
        let path = String(steps.joined().drop { $0 == "." })
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }
}

extension JSONValue {
    /// The order of the config's keys in the file, as in the documentation.
    /// Other keys go after these, by name.
    private static let configKeyOrder = ["maxConcurrentAgents", "workspaces"]
        + WorkspaceConfig.CodingKeys.allCases.map(\.rawValue)
        + DashboardSettings.autonomyKeys + PlanningConfig.CodingKeys.allCases.map(\.rawValue)

    /// The value as a person would write it in the config: indented, with the
    /// keys in the order above, and lists of plain values on one line.
    var configText: String { configText(indent: "") }

    private func configText(indent: String) -> String {
        let inner = indent + "  "
        switch self {
        case .object(let object) where !object.isEmpty:
            let rank = { (key: String) in Self.configKeyOrder.firstIndex(of: key) ?? .max }
            let keys = object.keys.sorted { (rank($0), $0) < (rank($1), $1) }
            return "{\n" + keys.map { key in
                "\(inner)\(JSONValue.string(key).scalarText): \(object[key]!.configText(indent: inner))"
            }.joined(separator: ",\n") + "\n\(indent)}"
        case .array(let values) where values.contains { if case .object = $0 { true } else { false } }:
            return "[\n" + values.map { inner + $0.configText(indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
        case .array(let values):
            return "[" + values.map { $0.configText(indent: indent) }.joined(separator: ", ") + "]"
        default:
            return scalarText
        }
    }

    private var scalarText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Only a number that is not finite fails, and JSON has none.
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}
