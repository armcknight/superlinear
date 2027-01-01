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

    /// A marker as the first word of a comment: the word in a string, or
    /// later in a comment's text, does not match.
    static var markerPattern: Regex<(Substring, Substring)> {
        /(?:\/\/+|\/\*+|^\*+|#+|--|<!--)\s*(TODO|FIXME)\b/
    }

    /// Inline code between backticks: a marker in it is not one.
    static var codeSpanPattern: Regex<(Substring, Substring)> {
        /(`+).*?\1/
    }

    /// The comment's marker in `text`: the first match of `markerPattern`
    /// outside inline code.
    static func markerMatch(in text: String) -> Regex<(Substring, Substring)>.Match? {
        let spans = text.matches(of: codeSpanPattern).map(\.range)
        return text.matches(of: markerPattern).first { match in
            !spans.contains { $0.overlaps(match.range) }
        }
    }

    static func diffArguments(number: PullRequest.Number) -> [String] {
        ["gh", "pr", "diff", "\(number)", "--color", "never"]
    }

    /// The added lines of a unified diff that hold a marker and name no issue,
    /// with their files and line numbers in the new version. A marker counts
    /// only as the first word of a comment, so the word in a string, or later
    /// in a comment's text, is not one. A marker in inline code, such as
    /// a comment that Markdown quotes between backticks, is not one either.
    static func parse(diff: String) -> [Todo] {
        // An issue identifier, such as `SPL-24`: a TODO naming one is tracked.
        let identifier = /\b[A-Z][A-Z0-9]*-[0-9]+\b/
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
                if let file, let match = markerMatch(in: text), let found = Marker(rawValue: String(match.output.1)),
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

    static let maxTitleLength = 80

    /// The words after the comment's marker, as the new issue's title, or a
    /// title naming the file when there are none. The same word earlier in
    /// the line, as in a string or inline code, does not start the title.
    static func title(_ todo: Todo) -> String {
        let end = markerMatch(in: todo.text)?.range.upperBound
            ?? todo.text.range(of: todo.marker.rawValue)?.upperBound
            ?? todo.text.endIndex
        let rest = todo.text[end...]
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
