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
    /// nor is one in a Swift file's multi-line string literal, such as a test's
    /// fixture diff.
    static func parse(diff: String) -> [Todo] {
        let marker = /(?:\/\/+|\/\*+|^\*+|#+|--|<!--)\s*(TODO|FIXME)\b/
        // An issue identifier, such as `SPL-24`: a TODO naming one is tracked.
        let identifier = /\b[A-Z][A-Z0-9]*-[0-9]+\b/
        let codeSpan = /(`+).*?\1/
        // A one-line Swift string literal, such as a test's expected text.
        let stringLiteral = /#*"(?:[^"\\]|\\.)*"#*/
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        var todos: [Todo] = []
        var file: String?
        var line = 0
        // The closing delimiter of the Swift multi-line string literal the
        // line is in, if any.
        var closing: String?
        for (index, raw) in lines.enumerated() {
            let isSwift = file?.hasSuffix(".swift") == true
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
                closing = isSwift ? closingAtHunkStart(lines[(index + 1)...]) : nil
            } else if raw.hasPrefix("+") || raw.hasPrefix(" ") {
                let text = raw.dropFirst().trimmingCharacters(in: .whitespaces)
                var code = text
                if isSwift {
                    if let delimiter = closing {
                        guard text.hasPrefix(delimiter) else {
                            line += 1
                            continue
                        }
                        // Code may follow the closing delimiter.
                        closing = nil
                        code = String(text.dropFirst(delimiter.count))
                    } else if let open = text.firstMatch(of: /(#*)"""$/) {
                        closing = "\"\"\"" + open.output.1
                    }
                    code = code.replacing(stringLiteral, with: "")
                }
                if raw.hasPrefix("+") {
                    let prose = code.replacing(codeSpan, with: "")
                    if let file, let match = prose.firstMatch(of: marker), let found = Marker(rawValue: String(match.output.1)),
                       text.firstMatch(of: identifier) == nil {
                        todos.append(Todo(file: file, line: line, marker: found, text: text))
                    }
                }
                line += 1
            }
        }
        return todos
    }

    /// The closing delimiter of the Swift multi-line string literal a hunk
    /// starts in, from the lines after its header, or nil when it starts in
    /// code: the first delimiter in the new version is a closing one, a line
    /// that starts with `"""`, when it starts in a literal.
    static func closingAtHunkStart(_ lines: ArraySlice<Substring>) -> String? {
        for raw in lines {
            if raw.hasPrefix("@@ ") || raw.hasPrefix("diff ") {
                return nil
            }
            guard raw.hasPrefix("+") || raw.hasPrefix(" ") else { continue }
            let text = raw.dropFirst().trimmingCharacters(in: .whitespaces)
            if let close = text.firstMatch(of: /^"""(#*)/) {
                return "\"\"\"" + close.output.1
            }
            if text.firstMatch(of: /"""#*$/) != nil {
                return nil
            }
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
