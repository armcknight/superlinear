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
    /// a comment that Markdown quotes between backticks, is not one either,
    /// and nor is one in a string literal, such as a test's fixture: between
    /// quotes on one line, or on the lines of a Swift multi-line string.
    static func parse(diff: String) -> [Todo] {
        let marker = /(?:\/\/+|\/\*+|^\*+|#+|--|<!--)\s*(TODO|FIXME)\b/
        // An issue identifier, such as `SPL-24`: a TODO naming one is tracked.
        let identifier = /\b[A-Z][A-Z0-9]*-[0-9]+\b/
        let codeSpan = /(`+).*?\1/
        let stringLiteral = /"(?:[^"\\]|\\.)*"/
        var todos: [Todo] = []
        var file: String?
        var line = 0
        // Where the hunk's current line is, as to Swift's multi-line strings.
        var place = Place.unknown
        // The markers found before the hunk showed whether they are in a string.
        var pending: [Todo] = []
        func endHunk() {
            todos += pending
            pending = []
            place = .unknown
        }
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("+++ ") {
                endHunk()
                let path = raw.dropFirst(4)
                file = path.hasPrefix("b/") ? String(path.dropFirst(2)) : (path == "/dev/null" ? nil : String(path))
            } else if raw.hasPrefix("--- ") || raw.hasPrefix("diff ") || raw.hasPrefix("index ") {
                continue
            } else if raw.hasPrefix("@@ ") {
                endHunk()
                // @@ -a,b +c,d @@: the new version's lines start at c.
                let start = raw.split(separator: " ").first { $0.hasPrefix("+") }?
                    .dropFirst().split(separator: ",").first
                line = start.flatMap { Int($0) } ?? 0
            } else if raw.hasPrefix("+") || raw.hasPrefix(" ") {
                let text = raw.dropFirst().trimmingCharacters(in: .whitespaces)
                let before = place
                if file?.hasSuffix(".swift") == true {
                    switch delimiter(text) {
                    case .opening(let pounds) where place == .unknown || place == .outside:
                        todos += pending
                        pending = []
                        place = .inString(pounds: pounds)
                    case .closing where place == .unknown:
                        // The hunk started in a string: its lines so far were in it.
                        pending = []
                        place = .outside
                    case .closing(let pounds) where place == .inString(pounds: pounds):
                        place = .outside
                    default:
                        break
                    }
                }
                let prose = text.replacing(codeSpan, with: "").replacing(stringLiteral, with: "")
                if raw.hasPrefix("+"), !(before.isInString && place.isInString),
                   let file, let match = prose.firstMatch(of: marker),
                   let found = Marker(rawValue: String(match.output.1)), text.firstMatch(of: identifier) == nil {
                    let todo = Todo(file: file, line: line, marker: found, text: text)
                    if place == .unknown { pending.append(todo) } else { todos.append(todo) }
                }
                line += 1
            }
        }
        endHunk()
        return todos
    }

    private enum Place: Equatable {
        /// No line of the hunk so far opened or closed a multi-line string.
        case unknown
        /// In a string whose delimiter has this many `#`, as a raw string's has.
        case inString(pounds: Int)
        case outside

        var isInString: Bool {
            if case .inString = self { true } else { false }
        }
    }

    private enum Delimiter {
        /// A line that ends with `\"\"\"`, as in `let diff = \"\"\"` or `#\"\"\"`.
        case opening(pounds: Int)
        /// A line that starts with `\"\"\"`, as in `\"\"\")` or `\"\"\"#`: only one
        /// with as many `#` as its opening line closes a string.
        case closing(pounds: Int)
    }

    private static func delimiter(_ text: String) -> Delimiter? {
        let quotes = "\"\"\""
        if text.hasPrefix(quotes) {
            return .closing(pounds: text.dropFirst(quotes.count).prefix { $0 == "#" }.count)
        }
        if text.hasSuffix(quotes) {
            return .opening(pounds: text.dropLast(quotes.count).reversed().prefix { $0 == "#" }.count)
        }
        return nil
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
