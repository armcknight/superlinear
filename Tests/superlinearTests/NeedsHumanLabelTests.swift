import Testing
@testable import superlinear

@Suite("The needs-human label after an agent ends without a pull request")
struct NeedsHumanLabelTests {
    private let human = ["Needs human", "Spike"]

    @Test("The first human label is added, unless the issue has a human label already")
    func add() {
        #expect(NeedsHumanLabel.toAdd(labels: [], humanLabels: human) == "Needs human")
        #expect(NeedsHumanLabel.toAdd(labels: ["Bug"], humanLabels: human) == "Needs human")
        #expect(NeedsHumanLabel.toAdd(labels: ["needs HUMAN"], humanLabels: human) == nil)
        #expect(NeedsHumanLabel.toAdd(labels: ["Spike"], humanLabels: human) == nil)
        #expect(NeedsHumanLabel.toAdd(labels: [], humanLabels: []) == nil)
    }

    @Test("A new agent takes off only superlinear's own label")
    func remove() {
        #expect(NeedsHumanLabel.toRemove(labels: ["Bug", "needs human"], humanLabels: human) == "Needs human")
        #expect(NeedsHumanLabel.toRemove(labels: ["Spike"], humanLabels: human) == nil)
        #expect(NeedsHumanLabel.toRemove(labels: [], humanLabels: human) == nil)
        #expect(NeedsHumanLabel.toRemove(labels: ["Needs human"], humanLabels: []) == nil)
    }
}
