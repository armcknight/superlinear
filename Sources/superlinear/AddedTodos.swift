import Foundation

/// `TODO` and `FIXME` lines a pull request added, from its diff, each
/// proposed as a new issue once it merges.
enum AddedTodos {
    /// The word that marks the line.
    enum Marker: String, CaseIterable, Sendable {
        case todo = "TODO"
        case fixme = "FIXME"
    }

    struct Todo: Equatable {
        var file: String
        var line: Int
        var marker: Marker
        /// The added line, trimmed.
        var text: String
    }

    static func diffArguments(number: PullRequest.Number) -> [String] {
        ["gh", "pr", "diff", "\(number)", "--color", "never"]
    }

    /// The added lines of a unified diff that hold a marker and name no issue,
    /// with their files and line numbers in the new version. A marker counts
    /// only as the first word of a comment, so the word in a string, or later
    /// in a comment's text, is not one. A marker in inline code, such as
    /// a comment that Markdown quotes between backticks, is not one either.
    /// A comment that only a diff's `+` or `-` comes before is a test
    /// fixture's diff line in a string, not a comment.
    /// Test files are skipped: see `isTest`.
    static func parse(diff: String) -> [Todo] {
        let marker = /(?:\/\/+|\/\*+|^\*+|#+|--|<!--)\s*(TODO|FIXME)\b/
        // An issue identifier, such as `SPL-24`: a TODO naming one is tracked.
        let identifier = /\b[A-Z][A-Z0-9]*-[0-9]+\b/
        let diffPrefix = /(?:[+\-]\s*)+/
        let codeSpan = /(`+).*?\1/
        var todos: [Todo] = []
        var file: String?
        var line = 0
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("+++ ") {
                let path = raw.dropFirst(4)
                file = path.hasPrefix("b/") ? String(path.dropFirst(2)) : (path == "/dev/null" ? nil : String(path))
            } else if raw.hasPrefix("--- ") || raw.hasPrefix("diff ") || raw.hasPrefix("index ") {
                continue
            } else if raw.hasPrefix("@@ ") {
                // @@ -a,b +c,d @@: the new version's lines start at c.
                let start = raw.split(separator: " ").first { $0.hasPrefix("+") }?
                    .dropFirst().split(separator: ",").first
                line = start.flatMap { Int($0) } ?? 0
            } else if raw.hasPrefix("+") {
                let text = raw.dropFirst().trimmingCharacters(in: .whitespaces)
                let prose = text.replacing(codeSpan, with: "")
                if let file, !isTest(file), let match = prose.firstMatch(of: marker), let found = Marker(rawValue: String(match.output.1)),
                   prose[..<match.range.lowerBound].wholeMatch(of: diffPrefix) == nil,
                   text.firstMatch(of: identifier) == nil {
                    todos.append(Todo(file: file, line: line, marker: found, text: text))
                }
                line += 1
            } else if raw.hasPrefix(" ") {
                line += 1
            }
        }
        return todos
    }

    /// The directories whose files are tests or their data, in any case.
    static let testDirectories: Set<String> = [
        "test", "tests", "spec", "specs", "__tests__", "__mocks__", "fixture", "fixtures", "testdata",
    ]

    /// Whether `path` is a test file or test data, whose markers are
    /// fixtures, such as a diff a test parses, and not work: a file under a
    /// test directory, or one whose directory ends in `Tests`, such as
    /// `Tests/superlinearTests/`, or one named as a test, such as
    /// `ATests.swift`, `a_test.go`, `test_a.py`, `a.test.ts` or `a_spec.rb`.
    static func isTest(_ path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        guard let name = components.last else { return false }
        if components.dropLast().contains(where: { testDirectories.contains($0.lowercased()) || $0.lowercased().hasSuffix("tests") }) {
            return true
        }
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        let lower = name.lowercased()
        return ["Tests", "Test", "Spec"].contains { stem.hasSuffix($0) }
            || ["_test", "-test", "_spec"].contains { stem.lowercased().hasSuffix($0) }
            || stem.lowercased().hasPrefix("test_")
            || lower.contains(".test.") || lower.contains(".spec.")
    }

    static let maxTitleLength = 80

    /// The words after the marker, as the new issue's title, or a title
    /// naming the file when there are none.
    static func title(_ todo: Todo) -> String {
        let rest = todo.text.components(separatedBy: todo.marker.rawValue).dropFirst().joined(separator: todo.marker.rawValue)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":-–—()*/#").union(.whitespaces))
        let name = URL(fileURLWithPath: todo.file).lastPathComponent
        let title = rest.isEmpty ? "Resolve the \(todo.marker.rawValue) in \(name)" : "\(todo.marker.rawValue) in \(name): \(rest)"
        return title.count > maxTitleLength ? String(title.prefix(maxTitleLength - 1)) + "…" : title
    }

    /// `issueId` is the agent's Linear issue, which the new one follows from;
    /// nil for a GitHub issue's pull request.
    static func draft(
        _ todo: Todo, pullRequest: PullRequest, agentIssue: LinearIssue.Identifier, issueId: LinearIssue.ID?, teamId: LinearTeam.ID
    ) -> ProposalDraft {
        let description = """
            Pull request #\(pullRequest.number) for \(agentIssue) added this \(todo.marker.rawValue) at \
            `\(todo.file):\(todo.line)`:

            ```
            \(todo.text)
            ```
            """
        return ProposalDraft(
            payload: .createIssue(
                teamId: teamId, projectId: nil, title: title(todo), description: description, relatedIssueId: issueId
            ),
            target: .team(teamId),
            reason: "A merged pull request for \(agentIssue) left a \(todo.marker.rawValue)",
            source: ProposalSource(kind: .pullRequest, value: pullRequest.url, issue: agentIssue)
        )
    }
}
