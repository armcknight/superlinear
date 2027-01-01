import Foundation

/// The label that says an issue waits for a person because its agent ended
/// without a pull request. It shows in Linear what `superlinear status`
/// lists under "Finished without a pull request": the issue stays started,
/// and no agent works on it.
enum NeedsHumanLabel {
    /// The label superlinear puts on such an issue: the first of the
    /// workspace's `humanLabels`, or nil when it has none.
    static func label(humanLabels: [String]) -> String? {
        humanLabels.first
    }

    /// The label to add to an issue with `labels`: nil when it has one of
    /// `humanLabels` already, or when there are none.
    static func toAdd(labels: [String], humanLabels: [String]) -> String? {
        guard let label = label(humanLabels: humanLabels) else { return nil }
        let human = Set(humanLabels.map { $0.lowercased() })
        return labels.contains { human.contains($0.lowercased()) } ? nil : label
    }

    /// The label to take off an issue with `labels` when a new agent is
    /// queued for it: superlinear's own label, if the issue has it. Other
    /// human labels were put there by a person, and stay.
    static func toRemove(labels: [String], humanLabels: [String]) -> String? {
        guard let label = label(humanLabels: humanLabels) else { return nil }
        return labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame } ? label : nil
    }
}
