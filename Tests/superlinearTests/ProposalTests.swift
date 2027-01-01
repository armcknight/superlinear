import Foundation
import Testing
@testable import superlinear

/// Linear as proposals see it, kept in memory, recording every write.
private actor FakeLinear: LinearWriting {
    var issues: [LinearIssue.ID: EditableIssue] = [:]
    var openMatches: [IssueMatch] = []
    var specs: [String: SpecText] = [:]
    var labels: [String: LinearLabel.ID] = [:]
    var writes: [String] = []
    var failWrites = false
    var failAttachments = false

    init(issues: [EditableIssue] = [], openMatches: [IssueMatch] = []) {
        self.issues = Dictionary(uniqueKeysWithValues: issues.map { ($0.id, $0) })
        self.openMatches = openMatches
    }

    func setFailWrites(_ fail: Bool) { failWrites = fail }
    func setFailAttachments(_ fail: Bool) { failAttachments = fail }

    private func written(_ description: String) throws -> JSONValue {
        if failWrites { throw LinearClientError.apiError(["offline"]) }
        writes.append(description)
        return .object(["success": .bool(true), "write": .string(description)])
    }

    func editableIssue(id: LinearIssue.ID) async throws -> EditableIssue {
        guard let issue = issues[id] else { throw LinearClientError.apiError(["Entity not found"]) }
        return issue
    }

    func openIssues(like title: String, teamId: LinearTeam.ID) async throws -> [IssueMatch] { openMatches }

    func labelId(named name: String, teamId: LinearTeam.ID) async throws -> LinearLabel.ID {
        if let id = labels[name] { return id }
        labels[name] = LinearLabel.ID(rawValue: "label-\(labels.count)")
        writes.append("create label \(name)")
        return labels[name]!
    }

    func createIssue(
        teamId: LinearTeam.ID, projectId: LinearProject.ID?, title: String, description: String,
        labelIds: [LinearLabel.ID], stateId: LinearState.ID?
    ) async throws -> CreatedIssue {
        let response = try written("create \(title) state=\(stateId?.rawValue ?? "default") labels=\(labelIds.map(\.rawValue)) description=\(description)")
        return CreatedIssue(id: "new", identifier: "NEW-1", url: nil, response: response)
    }

    func updateIssueDescription(id: LinearIssue.ID, description: String) async throws -> JSONValue {
        let response = try written("edit \(id)")
        issues[id]?.description = description
        return response
    }

    func closeIssue(id: LinearIssue.ID) async throws -> JSONValue { try written("close \(id)") }
    func promoteIssue(id: LinearIssue.ID) async throws -> JSONValue { try written("promote \(id)") }

    func createRelation(issueId: LinearIssue.ID, relatedIssueId: LinearIssue.ID, type: LinearRelationType) async throws -> JSONValue {
        try written("relate \(issueId) \(type) \(relatedIssueId)")
    }

    func spec(of target: ProposalTarget) async throws -> SpecText {
        guard let spec = specs[target.rawID] else { throw LinearClientError.apiError(["Entity not found"]) }
        return spec
    }

    func setSpec(_ spec: SpecText, id: String) { specs[id] = spec }

    func updateSpec(of target: ProposalTarget, content: String) async throws -> JSONValue {
        try written("spec \(target.rawID)")
    }

    func postProjectUpdate(projectId: LinearProject.ID, body: String) async throws -> JSONValue {
        try written("update \(projectId) \(body)")
    }

    func attachFile(issueId: LinearIssue.ID, attachment: ProposalAttachment) async throws {
        if failAttachments { throw LinearClientError.apiError(["upload failed"]) }
        _ = try written("attach \(attachment.title) to \(issueId)")
    }
}

private let screenshot = ProposalAttachment(path: "/tmp/shot.png", title: "Screenshot", contentType: "image/png")
private let crashLog = ProposalAttachment(path: "/tmp/crash.log", title: "Crash log", contentType: "text/plain")

private let source = ProposalSource(kind: .pullRequest, value: "https://github.com/o/r/pull/7")
private let proposedAt = Date(timeIntervalSince1970: 1_700_000_000)

private func issue(
    _ id: String = "i1", description: String = "", labels: [String] = [], state: LinearStateType = .backlog,
    updatedAt: Date = proposedAt
) -> EditableIssue {
    EditableIssue(
        id: LinearIssue.ID(rawValue: id), identifier: .init(rawValue: id.uppercased()), description: description, updatedAt: updatedAt,
        labels: labels, stateType: state, teamId: "team"
    )
}

private func draft(
    _ payload: ProposalPayload, target: ProposalTarget = .issue("i1"),
    updatedAt: Date? = proposedAt
) -> ProposalDraft {
    ProposalDraft(payload: payload, target: target, reason: "because", source: source, targetUpdatedAt: updatedAt)
}

private func newIssue(
    _ title: String, relatedTo related: LinearIssue.ID? = nil, description: String = "Do it.",
    attachments: [ProposalAttachment]? = nil
) -> ProposalDraft {
    var draft = draft(
        .createIssue(teamId: "team", projectId: nil, title: title, description: description, relatedIssueId: related),
        target: .team("team"), updatedAt: nil
    )
    draft.attachments = attachments
    return draft
}

private func engine(
    _ linear: FakeLinear, autonomy: Autonomy = Autonomy(), audit: AuditLog = AuditLog(directory: scratch()),
    duplicates: StubDuplicates = StubDuplicates(), autoCreatedIssueStates: [LinearStateType] = []
) -> ProposalEngine {
    ProposalEngine(
        workspace: "w", autonomy: autonomy, linear: linear, audit: audit, duplicates: duplicates,
        autoCreatedIssueStates: autoCreatedIssueStates)
}

private func scratch() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("superlinear-\(UUID().uuidString)")
}

private func stored(_ screening: ProposalEngine.Screening) throws -> (Proposal, Bool) {
    guard case .store(let proposal, let applyNow) = screening else {
        throw ProposalTestError.notStored("\(screening)")
    }
    return (proposal, applyNow)
}

private enum ProposalTestError: Error {
    case notStored(String)
}

@Suite("Proposal trust levels")
struct TrustLevelTests {
    @Test("By default relations apply at once and everything else waits for review in Linear")
    func defaults() {
        let autonomy = Autonomy()
        for kind in ProposalKind.allCases {
            #expect(autonomy.level(for: kind) == (kind == .addRelation ? .auto : .review))
        }
    }

    @Test("An auto proposal is stored to apply now, a review one to wait")
    func autoAppliesNow() async throws {
        let linear = FakeLinear(issues: [issue()])
        let (relation, relationNow) = try stored(await engine(linear).screen(
            draft(.addRelation(relatedIssueId: "i2", type: .blocks)), existing: []
        ))
        #expect(relationNow)
        #expect(relation.trust == .auto && relation.status == .pending)

        let (close, closeNow) = try stored(await engine(linear).screen(draft(.closeIssue), existing: []))
        #expect(!closeNow)
        #expect(close.trust == .review)
    }

    @Test("A kind set to never is not proposed, and config overrides apply")
    func overrides() async throws {
        let linear = FakeLinear(issues: [issue()])
        let autonomy = Autonomy(overrides: [.addRelation: .never, .closeIssue: .auto])
        let relation = try await engine(linear, autonomy: autonomy)
            .screen(draft(.addRelation(relatedIssueId: "i2", type: .blocks)), existing: [])
        guard case .skip = relation else {
            Issue.record("A relation set to never was stored: \(relation)")
            return
        }
        let (_, closeNow) = try stored(await engine(linear, autonomy: autonomy).screen(draft(.closeIssue), existing: []))
        #expect(closeNow)
    }
}

@Suite("Proposal duplicates")
struct ProposalDuplicateTests {
    @Test("A rejected proposal is not proposed again with the same kind and target")
    func rejectedNotAgain() async throws {
        let linear = FakeLinear(issues: [issue()])
        var state = State()
        let (proposal, _) = try stored(await engine(linear).screen(draft(.closeIssue), existing: []))
        state.recordProposal(proposal, workspace: "w")
        let rejected = state.rejectProposal(id: proposal.id, reason: "keep it", workspace: "w")
        #expect(rejected)

        let again = try await engine(linear).screen(draft(.closeIssue), existing: state.proposals(workspace: "w"))
        guard case .skip(let reason) = again else {
            Issue.record("A rejected proposal was proposed again")
            return
        }
        #expect(reason.contains("rejected"))

        // Another target is another proposal.
        _ = try stored(await engine(linear).screen(
            draft(.closeIssue, target: .issue("i2")), existing: state.proposals(workspace: "w")
        ))
    }

    @Test("A pending proposal is not stored twice, but an expired one may come again")
    func pendingNotTwice() async throws {
        let linear = FakeLinear()
        var (proposal, _) = try stored(await engine(linear).screen(newIssue("Add retries"), existing: []))
        let twice = try await engine(linear).screen(newIssue("add  retries!"), existing: [proposal])
        guard case .skip = twice else {
            Issue.record("The same new issue was stored twice")
            return
        }
        proposal.status = .expired
        _ = try stored(await engine(linear).screen(newIssue("Add retries"), existing: [proposal]))
    }

    @Test("A new issue with no candidates is not compared")
    func noCandidates() async throws {
        let duplicates = StubDuplicates(.possible(keys: ["SPL-9"]))
        let (proposal, _) = try stored(await engine(FakeLinear(), duplicates: duplicates).screen(newIssue("Retry failed syncs"), existing: []))
        #expect(proposal.kind == .createIssue)
        #expect(proposal.possibleDuplicates == nil)
        #expect(duplicates.questions.isEmpty)
    }

    @Test("The agent compares a new issue with the open issues Linear's search finds")
    func distinct() async throws {
        let duplicates = StubDuplicates(.distinct)
        let linear = FakeLinear(openMatches: [match("Rewrite the status report")])
        let (proposal, _) = try stored(await engine(linear, duplicates: duplicates).screen(newIssue("Retry failed syncs"), existing: []))
        #expect(proposal.kind == .createIssue)
        #expect(duplicates.questions.map { $0.candidates.map(\.key) } == [["SPL-9"]])
        #expect(duplicates.questions.first?.candidates.first?.description == "The report.")
    }

    @Test("A new issue that is the same work as an open one, adding nothing, is not proposed")
    func duplicateIssueDropped() async throws {
        let linear = FakeLinear(openMatches: [match("Make sync robust to network errors")])
        let screening = try await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "")))
            .screen(newIssue("Retry failed syncs"), existing: [])
        guard case .skip(let reason) = screening else {
            Issue.record("A duplicate issue was stored: \(screening)")
            return
        }
        #expect(reason.contains("SPL-9"))
    }

    @Test("A new issue that is the same work as an open one, following from another, becomes a relation")
    func duplicateBecomesRelation() async throws {
        let linear = FakeLinear(openMatches: [match("Make sync robust to network errors")])
        let (proposal, applyNow) = try stored(await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "")))
            .screen(newIssue("Retry failed syncs", relatedTo: "i3"), existing: []))
        #expect(proposal.payload == .addRelation(relatedIssueId: "i9", type: .related))
        #expect(proposal.target == .issue("i3"))
        #expect(applyNow)
    }

    @Test("What a duplicate adds is merged into the open issue's managed block")
    func duplicateMergedIntoBlock() async throws {
        let open = issue("i9", description: "Mine.\n\n<!-- superlinear -->\nNotes.\n<!-- /superlinear -->")
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let (proposal, applyNow) = try stored(await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "Back off 5 s.")))
            .screen(newIssue("Retry failed syncs", relatedTo: "i3"), existing: []))
        #expect(proposal.payload == .editIssue(oldText: "Notes.", newText: "Notes.\n\n### Also from \"Retry failed syncs\"\n\nBack off 5 s."))
        #expect(proposal.target == .issue("i9", name: "I9"))
        #expect(proposal.targetUpdatedAt == proposedAt)
        #expect(proposal.reason.contains("SPL-9"))
        #expect(!applyNow)
    }

    @Test("A duplicate's files go with what it adds to the open issue, and are attached to it when the edit is applied")
    func duplicateKeepsAttachmentsForIssue() async throws {
        let open = issue("i9", description: "Make it robust.", labels: ["superlinear"])
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let (proposal, _) = try stored(await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "Back off.")))
            .screen(newIssue("Retry failed syncs", attachments: [screenshot, crashLog]), existing: []))
        #expect(proposal.kind == .editIssue)
        #expect(proposal.attachments == [screenshot, crashLog])

        let result = await engine(linear).apply(proposal)
        #expect(result.status == .applied)
        #expect(await linear.writes == ["edit i9", "attach Screenshot to i9", "attach Crash log to i9"])
    }

    @Test("A failure to attach a file does not undo an applied edit")
    func attachFailureKeepsEdit() async throws {
        let linear = FakeLinear(issues: [issue(description: "Old", labels: ["superlinear"])])
        var proposal = Proposal(draft(.editIssue(oldText: "Old", newText: "New")), trust: .auto)
        proposal.attachments = [screenshot]
        await linear.setFailAttachments(true)
        let result = await engine(linear).apply(proposal)
        #expect(result.status == .applied)
        #expect(await linear.issues["i1"]?.description == "New")
        #expect(result.lastError == nil)
    }

    @Test("What a duplicate adds is merged into the description of an issue superlinear created")
    func duplicateMergedIntoDescription() async throws {
        let open = issue("i9", description: "Make it robust.", labels: ["superlinear"])
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let (proposal, _) = try stored(await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "Back off.")))
            .screen(newIssue("Retry failed syncs"), existing: []))
        #expect(proposal.payload == .editIssue(
            oldText: "Make it robust.", newText: "Make it robust.\n\n### Also from \"Retry failed syncs\"\n\nBack off."))
    }

    @Test("A duplicate of a hands-off issue is not merged into it")
    func duplicateOfHandsOff() async throws {
        let open = issue("i9", labels: ["superlinear: hands off"])
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let screening = try await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "Back off.")))
            .screen(newIssue("Retry failed syncs"), existing: [])
        guard case .skip = screening else {
            Issue.record("A duplicate of a hands-off issue was stored: \(screening)")
            return
        }
    }

    @Test("A new issue that is the same work as a rejected proposal is not proposed")
    func duplicateOfRejected() async throws {
        var earlier = Proposal(newIssue("Make sync robust"), trust: .review, now: proposedAt)
        earlier.status = .rejected
        let duplicates = StubDuplicates(.duplicate(key: DuplicateCandidate.Key(rawValue: "proposal-\(earlier.id.rawValue.prefix(8))"), added: "More."))
        let screening = try await engine(FakeLinear(), duplicates: duplicates).screen(newIssue("Retry failed syncs"), existing: [earlier])
        guard case .skip(let reason) = screening else {
            Issue.record("A duplicate of a rejected proposal was stored: \(screening)")
            return
        }
        #expect(reason.contains("rejected"))
    }

    @Test("A new issue that is the same work as a pending proposal not yet in Linear is merged into it")
    func duplicateOfPending() async throws {
        let earlier = Proposal(newIssue("Make sync robust", description: "Robust."), trust: .review, now: proposedAt)
        let duplicates = StubDuplicates(.duplicate(key: DuplicateCandidate.Key(rawValue: "proposal-\(earlier.id.rawValue.prefix(8))"), added: "Back off."))
        let screening = try await engine(FakeLinear(), duplicates: duplicates).screen(newIssue("Retry failed syncs"), existing: [earlier])
        guard case .merge(let merged) = screening else {
            Issue.record("A duplicate of a pending proposal was not merged: \(screening)")
            return
        }
        #expect(merged.id == earlier.id)
        #expect(merged.payload == .createIssue(
            teamId: "team", projectId: nil, title: "Make sync robust",
            description: "Robust.\n\n### Also from \"Retry failed syncs\"\n\nBack off.", relatedIssueId: nil))
        #expect(merged.attachments == nil)
    }

    @Test("A new issue merged into a pending proposal adds its files to the proposal's, once each")
    func duplicateOfPendingKeepsAttachments() async throws {
        let earlier = Proposal(newIssue("Make sync robust", attachments: [screenshot]), trust: .review, now: proposedAt)
        let duplicates = StubDuplicates(.duplicate(key: DuplicateCandidate.Key(rawValue: "proposal-\(earlier.id.rawValue.prefix(8))"), added: "Back off."))
        let screening = try await engine(FakeLinear(), duplicates: duplicates)
            .screen(newIssue("Retry failed syncs", attachments: [screenshot, crashLog]), existing: [earlier])
        guard case .merge(let merged) = screening else {
            Issue.record("A duplicate of a pending proposal was not merged: \(screening)")
            return
        }
        #expect(merged.attachments == [screenshot, crashLog])
    }

    @Test("A new issue with no new text but new files adds a line that names them to a pending proposal, with the files")
    func textlessDuplicateOfPendingKeepsAttachments() async throws {
        let earlier = Proposal(newIssue("Make sync robust", description: "Robust.", attachments: [screenshot]), trust: .review, now: proposedAt)
        let duplicates = StubDuplicates(.duplicate(key: DuplicateCandidate.Key(rawValue: "proposal-\(earlier.id.rawValue.prefix(8))"), added: ""))
        let screening = try await engine(FakeLinear(), duplicates: duplicates)
            .screen(newIssue("Retry failed syncs", attachments: [screenshot, crashLog]), existing: [earlier])
        guard case .merge(let merged) = screening else {
            Issue.record("A textless duplicate with new files was not merged: \(screening)")
            return
        }
        #expect(merged.payload == .createIssue(
            teamId: "team", projectId: nil, title: "Make sync robust",
            description: "Robust.\n\n### Also from \"Retry failed syncs\"\n\nAttached: Crash log.", relatedIssueId: nil))
        #expect(merged.attachments == [screenshot, crashLog])
    }

    @Test("A new issue with no new text and only files a pending proposal has already is not proposed")
    func textlessDuplicateOfPendingWithSameFiles() async throws {
        let earlier = Proposal(newIssue("Make sync robust", attachments: [screenshot]), trust: .review, now: proposedAt)
        let duplicates = StubDuplicates(.duplicate(key: DuplicateCandidate.Key(rawValue: "proposal-\(earlier.id.rawValue.prefix(8))"), added: ""))
        let screening = try await engine(FakeLinear(), duplicates: duplicates)
            .screen(newIssue("Retry failed syncs", attachments: [screenshot]), existing: [earlier])
        guard case .skip = screening else {
            Issue.record("A textless duplicate with no new files was stored: \(screening)")
            return
        }
    }

    @Test("A new issue with no new text but files becomes an edit that names them on the open issue and attaches them")
    func textlessDuplicateKeepsAttachmentsForIssue() async throws {
        let open = issue("i9", description: "Make it robust.", labels: ["superlinear"])
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let (proposal, _) = try stored(await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "")))
            .screen(newIssue("Retry failed syncs", relatedTo: "i3", attachments: [screenshot, crashLog]), existing: []))
        #expect(proposal.payload == .editIssue(
            oldText: "Make it robust.",
            newText: "Make it robust.\n\n### Also from \"Retry failed syncs\"\n\nAttached: Screenshot, Crash log."))
        #expect(proposal.target == .issue("i9", name: "I9"))
        #expect(proposal.attachments == [screenshot, crashLog])

        let result = await engine(linear).apply(proposal)
        #expect(result.status == .applied)
        #expect(await linear.writes == ["edit i9", "attach Screenshot to i9", "attach Crash log to i9"])
    }

    @Test("A new issue with no new text but files, the same work as a hands-off issue, is not proposed")
    func textlessDuplicateOfHandsOff() async throws {
        let open = issue("i9", labels: ["superlinear: hands off"])
        let linear = FakeLinear(issues: [open], openMatches: [match("Make sync robust to network errors")])
        let screening = try await engine(linear, duplicates: StubDuplicates(.duplicate(key: "SPL-9", added: "")))
            .screen(newIssue("Retry failed syncs", attachments: [screenshot]), existing: [])
        guard case .skip = screening else {
            Issue.record("A duplicate of a hands-off issue was stored: \(screening)")
            return
        }
    }

    @Test("A proposed issue in Linear is compared as the issue it is, once")
    func postedProposalIsAnIssue() async throws {
        var earlier = Proposal(newIssue("Make sync robust", description: "Robust."), trust: .review, now: proposedAt)
        earlier.post = ProposalPost(form: .triageIssue, issueId: "i9", issueIdentifier: "SPL-9", url: "https://l/SPL-9", postedAt: proposedAt)
        var rejected = Proposal(newIssue("Old idea"), trust: .review, now: proposedAt)
        rejected.status = .rejected
        let candidates = DuplicateCandidate.gather(
            teamId: "team", matches: [match("Make sync robust"), IssueMatch(id: "i10", identifier: "SPL-10", title: "Other")],
            existing: [earlier, rejected])
        #expect(candidates.map(\.key) == ["SPL-9", DuplicateCandidate.Key(rawValue: "proposal-\(rejected.id.rawValue.prefix(8))"), "SPL-10"])
        #expect(candidates.first?.description == "Robust.")
        #expect(candidates[1].possible.note == "rejected proposal")
    }

    @Test("A new issue that may repeat others waits for review, with them listed")
    func possibleDuplicates() async throws {
        let linear = FakeLinear(openMatches: [match("Make sync robust"), IssueMatch(id: "i10", identifier: "SPL-10", title: "Other")])
        let autonomy = Autonomy(overrides: [.createIssue: .auto])
        let (proposal, applyNow) = try stored(await engine(linear, autonomy: autonomy, duplicates: StubDuplicates(.possible(keys: ["SPL-9"])))
            .screen(newIssue("Retry failed syncs"), existing: []))
        #expect(proposal.kind == .createIssue)
        #expect(proposal.possibleDuplicates == [PossibleDuplicate(name: "SPL-9", title: "Make sync robust", url: "https://l/SPL-9")])
        #expect(proposal.trust == .review)
        #expect(!applyNow)
    }

    @Test("A new issue that could not be compared lists every candidate")
    func checkFailed() async throws {
        let linear = FakeLinear(openMatches: [match("Make sync robust"), IssueMatch(id: "i10", identifier: "SPL-10", title: "Other")])
        let (proposal, _) = try stored(await engine(linear, duplicates: StubDuplicates(nil)).screen(newIssue("Retry failed syncs"), existing: []))
        #expect(proposal.possibleDuplicates?.map(\.name) == ["SPL-9", "SPL-10"])
    }

    @Test("The agent's answer is read, and keys that are not candidates dropped")
    func verdicts() throws {
        let keys: [DuplicateCandidate.Key] = ["SPL-9", "SPL-10"]
        #expect(try DuplicatePrompt.verdict(from: #"{"verdict": "distinct", "of": []}"#, keys: keys) == .distinct)
        #expect(try DuplicatePrompt.verdict(
            from: "Here:\n```json\n{\"verdict\": \"duplicate\", \"of\": [\"SPL-9\"], \"added\": \" More. \"}\n```", keys: keys)
            == .duplicate(key: "SPL-9", added: "More."))
        #expect(try DuplicatePrompt.verdict(from: #"{"verdict": "possible", "of": ["SPL-9", "SPL-1"]}"#, keys: keys) == .possible(keys: ["SPL-9"]))
        #expect(try DuplicatePrompt.verdict(from: #"{"verdict": "duplicate", "of": ["SPL-9", "SPL-10"]}"#, keys: keys)
            == .possible(keys: ["SPL-9", "SPL-10"]))
        #expect(try DuplicatePrompt.verdict(from: #"{"verdict": "duplicate", "of": ["SPL-1"]}"#, keys: keys) == .distinct)
        #expect(throws: DuplicateCheckError.self) { try DuplicatePrompt.verdict(from: "No idea", keys: keys) }
        #expect(throws: DuplicateCheckError.self) { try DuplicatePrompt.verdict(from: #"{"verdict": "maybe"}"#, keys: keys) }
    }

    @Test("The prompt gives the new issue and each candidate, with long descriptions cut short")
    func prompt() {
        var rejected = Proposal(newIssue("Old idea"), trust: .review, now: proposedAt)
        rejected.status = .rejected
        let long = String(repeating: "x", count: DuplicateQuestion.maxDescription + 10)
        let prompt = DuplicatePrompt.render(DuplicateQuestion(
            title: "Retry failed syncs", description: "Retry.", candidates: [.issue(match("Make sync robust", description: long)), .proposal(rejected)]))
        #expect(prompt.contains("Title: Retry failed syncs"))
        #expect(prompt.contains("### SPL-9: Make sync robust"))
        #expect(prompt.contains("(Cut short.)"))
        #expect(!prompt.contains(long))
        #expect(prompt.contains("### proposal-\(rejected.id.rawValue.prefix(8)): Old idea\n(A proposal the owner rejected.)"))
    }
}

private func match(_ title: String, description: String = "The report.") -> IssueMatch {
    IssueMatch(id: "i9", identifier: "SPL-9", title: title, description: description, url: "https://l/SPL-9")
}

@Suite("Proposal expiry")
struct ProposalExpiryTests {
    @Test("Pending proposals put in Linear longer ago than the expiry expire; others stay")
    func expiry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        func post(_ daysAgo: Double) -> ProposalPost {
            ProposalPost(form: .triageIssue, issueId: "i", postedAt: now.addingTimeInterval(-daysAgo * day))
        }
        var state = State()
        var old = Proposal(newIssue("Old"), trust: .review, id: "old", now: now.addingTimeInterval(-20 * day))
        old.post = post(8)
        var fresh = Proposal(newIssue("Fresh"), trust: .review, id: "fresh", now: now.addingTimeInterval(-20 * day))
        fresh.post = post(6)
        // Not in Linear yet, so it waits however old it is.
        let unseen = Proposal(newIssue("Unseen"), trust: .review, id: "unseen", now: now.addingTimeInterval(-60 * day))
        var rejected = Proposal(newIssue("Rejected"), trust: .review, id: "rejected", now: now.addingTimeInterval(-90 * day))
        rejected.status = .rejected
        rejected.decidedAt = now.addingTimeInterval(-89 * day)
        var applied = Proposal(newIssue("Applied"), trust: .auto, id: "applied", now: now.addingTimeInterval(-40 * day))
        applied.status = .applied
        applied.decidedAt = now.addingTimeInterval(-40 * day)
        for proposal in [old, fresh, unseen, rejected, applied] { state.recordProposal(proposal, workspace: "w") }

        let expired = state.expireProposals(olderThanDays: 7, workspace: "w", now: now).map(\.id)

        #expect(expired == ["old"])
        let byId = Dictionary(uniqueKeysWithValues: state.proposals(workspace: "w").map { ($0.id, $0) })
        #expect(byId["old"]?.status == .expired)
        #expect(byId["old"]?.decidedAt == now)
        #expect(byId["fresh"]?.status == .pending)
        #expect(byId["unseen"]?.status == .pending)
        // Rejections stay to keep the change from coming back; old applied ones go.
        #expect(byId["rejected"]?.status == .rejected)
        #expect(byId["applied"] == nil)
    }

    @Test("The expiry and autonomy come from the workspace config")
    func config() throws {
        let config = try Config.decoded(from: Data("""
        {"workspaces": [
          {"name": "a", "apiKey": "k", "repoPath": "~/r"},
          {"name": "b", "apiKey": "k", "repoPath": "~/r", "proposalExpiryDays": 3,
           "autonomy": {"createIssue": "auto", "addRelation": "never"}}
        ]}
        """.utf8))
        #expect(config.workspaces[0].proposalExpiryDays == 7)
        #expect(config.workspaces[0].autonomy == Autonomy())
        #expect(config.workspaces[1].proposalExpiryDays == 3)
        #expect(config.workspaces[1].autonomy.level(for: .createIssue) == .auto)
        #expect(config.workspaces[1].autonomy.level(for: .addRelation) == .never)
        #expect(config.workspaces[1].autonomy.level(for: .editIssue) == .review)
    }

    @Test("A config from before proposals were reviewed in Linear still names the review level")
    func formerLevelName() throws {
        let config = try Config.decoded(from: Data("""
        {"workspaces": [{"name": "a", "apiKey": "k", "repoPath": "~/r", "autonomy": {"createIssue": "standup"}}]}
        """.utf8))
        #expect(config.workspaces[0].autonomy.level(for: .createIssue) == .review)
    }

    @Test("An unknown kind or level in autonomy is an error")
    func unknownAutonomy() {
        for autonomy in [#"{"createIssues": "auto"}"#, #"{"createIssue": "always"}"#] {
            #expect(throws: DecodingError.self) {
                try Config.decoded(from: Data("""
                {"workspaces": [{"name": "a", "apiKey": "k", "repoPath": "~/r", "autonomy": \(autonomy)}]}
                """.utf8))
            }
        }
    }
}

@Suite("Applying proposals")
struct ProposalApplyTests {
    @Test("The managed block keeps the owner's text")
    func managedBlock() {
        let owner = "Owner's words.\n\nMore of them."
        let added = ManagedBlock.replacing(in: owner, with: "First note")
        #expect(added == "Owner's words.\n\nMore of them.\n\n<!-- superlinear -->\nFirst note\n<!-- /superlinear -->")
        #expect(ManagedBlock.contents(of: added) == "First note")

        let surrounded = added + "\n\nWritten after."
        let replaced = ManagedBlock.replacing(in: surrounded, with: "Second note")
        #expect(replaced == "Owner's words.\n\nMore of them.\n\n<!-- superlinear -->\nSecond note\n<!-- /superlinear -->\n\nWritten after.")
        #expect(ManagedBlock.replacing(in: "", with: "Only") == "<!-- superlinear -->\nOnly\n<!-- /superlinear -->")
    }

    @Test("An edit to an issue superlinear did not create changes only its managed block")
    func editKeepsOwnerText() async throws {
        let linear = FakeLinear(issues: [issue(description: "Owner's text")])
        let proposal = Proposal(draft(.editIssue(oldText: "", newText: "Blocked by SPL-2")), trust: .review)
        let result = await engine(linear).apply(proposal)

        #expect(result.status == .applied)
        let description = try #require(await linear.issues["i1"]?.description)
        #expect(description.hasPrefix("Owner's text\n\n"))
        #expect(ManagedBlock.contents(of: description) == "Blocked by SPL-2")
    }

    @Test("An edit to an issue superlinear created replaces its description")
    func editOwnIssue() async throws {
        let linear = FakeLinear(issues: [issue(description: "Old", labels: ["Superlinear"])])
        let result = await engine(linear).apply(Proposal(draft(.editIssue(oldText: "Old", newText: "New")), trust: .review))
        #expect(result.status == .applied)
        #expect(await linear.issues["i1"]?.description == "New")
    }

    @Test("An issue whose description changed after the proposal is not overwritten, but goes back for review")
    func changedIssue() async throws {
        let edited = proposedAt.addingTimeInterval(60)
        let linear = FakeLinear(issues: [issue(description: "Edited by hand", labels: ["superlinear"], updatedAt: edited)])
        let result = await engine(linear).apply(Proposal(draft(.editIssue(oldText: "Old", newText: "Note")), trust: .auto))
        #expect(result.status == .pending)
        #expect(result.trust == .review)
        #expect(result.reviewNote?.contains("changed in Linear") == true)
        // Reviewed again against the issue as it is now.
        #expect(result.payload == .editIssue(oldText: "Edited by hand", newText: "Note"))
        #expect(result.targetUpdatedAt == edited)
        #expect(await linear.writes.isEmpty)
        #expect(await linear.issues["i1"]?.description == "Edited by hand")
    }

    @Test("A newer updatedAt alone, as from a comment, a reaction or a label, does not count as a change")
    func updatedOnly() async throws {
        let later = proposedAt.addingTimeInterval(3600)
        for payload in [ProposalPayload.editIssue(oldText: "Old", newText: "New"), .closeIssue, .promoteIssue] {
            let linear = FakeLinear(issues: [issue(description: "Old", labels: ["superlinear"], updatedAt: later)])
            let result = await engine(linear).apply(Proposal(draft(payload), trust: .review))
            #expect(result.status == .applied)
        }
    }

    @Test("Whitespace at the ends of the description does not count as a change")
    func trailingWhitespace() async throws {
        let linear = FakeLinear(issues: [issue(description: "Old\n", labels: ["superlinear"])])
        let result = await engine(linear).apply(Proposal(draft(.editIssue(oldText: "Old", newText: "New")), trust: .review))
        #expect(result.status == .applied)
    }

    @Test("Without a proposed time, text that differs from the proposal's old text counts as a change too")
    func changedText() async throws {
        let linear = FakeLinear(issues: [issue(description: "Old", labels: ["superlinear"])])
        let result = await engine(linear).apply(Proposal(
            draft(.editIssue(oldText: "Older", newText: "New"), updatedAt: nil), trust: .review
        ))
        #expect(result.status == .pending)
        #expect(result.reviewNote != nil)
    }

    @Test("An issue labelled hands off is never changed")
    func handsOff() async throws {
        let linear = FakeLinear(issues: [issue(labels: ["superlinear: hands off"])])
        for payload in [
            ProposalPayload.editIssue(oldText: "", newText: "Note"), .closeIssue, .promoteIssue,
            .addRelation(relatedIssueId: "i2", type: .related),
        ] {
            let result = await engine(linear).apply(Proposal(draft(payload), trust: .auto))
            #expect(result.status == .rejected)
            #expect(result.rejectionReason?.contains("hands off") == true)
        }
        #expect(await linear.writes.isEmpty)
    }

    @Test("A new issue gets the superlinear label, created once, and a Source line")
    func createIssue() async throws {
        let linear = FakeLinear()
        for _ in 0..<2 {
            let result = await engine(linear).apply(Proposal(newIssue("Add retries"), trust: .review))
            #expect(result.status == .applied)
        }
        let writes = await linear.writes
        #expect(writes.filter { $0 == "create label superlinear" }.count == 1)
        let created = try #require(writes.last)
        #expect(created.contains("labels=[\"label-0\"]"))
        #expect(created.hasSuffix("Do it.\n\nSource: https://github.com/o/r/pull/7"))
    }

    @Test("A new issue goes to the first ready state its team has, so an agent starts on it; without one, to the default")
    func createIssueReady() async throws {
        let linear = FakeLinear()
        _ = await engine(linear, autoCreatedIssueStates: [.started, .unstarted, .backlog])
            .apply(Proposal(newIssue("Add retries"), trust: .auto))
        _ = await engine(linear).apply(Proposal(newIssue("Add logging"), trust: .auto))
        let creates = await linear.writes.filter { $0.hasPrefix("create ") && !$0.hasPrefix("create label") }
        #expect(creates.count == 2)
        #expect(creates[0].hasPrefix("create Add retries state=todo "))
        #expect(creates[1].hasPrefix("create Add logging state=default "))
    }

    @Test("Config: an auto issue goes to the ready states in ready mode, and to Todo in new mode")
    func autoCreatedIssueStates() throws {
        func workspace(_ extra: String) throws -> WorkspaceConfig {
            let json = #"{"workspaces": [{"name": "w", "apiKey": "k", "repoPath": "~/r"\#(extra)}]}"#
            return try #require(try Config.decoded(from: Data(json.utf8)).workspaces.first)
        }
        #expect(try workspace("").autoCreatedIssueStates == [.unstarted])
        #expect(try workspace(#", "selection": "ready", "readyStates": ["backlog", "unstarted"]"#).autoCreatedIssueStates
            == [.backlog, .unstarted])
    }

    @Test("A promotion needs the issue still in the backlog")
    func promotion() async throws {
        let linear = FakeLinear(issues: [issue(state: .backlog), issue("i2", state: .unstarted)])
        #expect(await engine(linear).apply(Proposal(draft(.promoteIssue), trust: .review)).status == .applied)
        let moved = await engine(linear).apply(Proposal(
            draft(.promoteIssue, target: .issue("i2")), trust: .review
        ))
        #expect(moved.status == .pending)
        #expect(await linear.writes == ["promote i1"])
    }

    @Test("A spec change waits for review when the document's text changed since, and not for a newer updatedAt alone")
    func specChange() async throws {
        let linear = FakeLinear()
        let later = proposedAt.addingTimeInterval(3600)
        await linear.setSpec(SpecText(content: "Spec, edited", updatedAt: later), id: "d1")
        let target = ProposalTarget.document("d1", name: "Plan")
        let stale = await engine(linear).apply(Proposal(
            draft(.changeSpec(oldText: "Spec", newText: "Spec v2"), target: target), trust: .review
        ))
        #expect(stale.status == .pending)
        #expect(stale.reviewNote == "Plan changed in Linear after this was proposed")
        #expect(stale.payload == .changeSpec(oldText: "Spec, edited", newText: "Spec v2"))

        await linear.setSpec(SpecText(content: "Spec", updatedAt: later), id: "d1")
        let current = await engine(linear).apply(Proposal(
            draft(.changeSpec(oldText: "Spec", newText: "Spec v2"), target: target), trust: .review
        ))
        #expect(current.status == .applied)
    }

    @Test("Each applied change goes in the audit log, with Linear's response")
    func auditLog() async throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audit = AuditLog(directory: directory)
        let linear = FakeLinear(issues: [issue()])
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let applied = await engine(linear, audit: audit).apply(
            Proposal(draft(.addRelation(relatedIssueId: "i2", type: .blocks)), trust: .auto), now: now
        )
        // A change that was not made is not logged.
        await linear.setFailWrites(true)
        let failed = await engine(linear, audit: audit).apply(Proposal(draft(.closeIssue), trust: .review))
        #expect(failed.status == .pending)
        #expect(failed.lastError?.contains("offline") == true)

        let entries = try audit.entries(workspace: "w")
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.time == now)
        // The log keeps dates to the second, as the state file does.
        #expect(entry.proposal.id == applied.id)
        #expect(entry.proposal.status == .applied)
        #expect(entry.response["write"]?.stringValue == "relate i1 blocks i2")
        #expect(audit.fileURL(workspace: "w").lastPathComponent == "w.jsonl")
    }
}

@Suite("Proposal storage and listing")
struct ProposalStorageTests {
    @Test("Proposals survive the state file, and older state files have none")
    func roundTrip() throws {
        var state = State()
        var proposal = Proposal(
            draft(.editIssue(oldText: "a", newText: "b")), trust: .review, id: "p1",
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        proposal.reviewNote = "note"
        state.recordProposal(proposal, workspace: "w")
        state.recordProposal(Proposal(newIssue("New"), trust: .review, id: "p2", now: proposedAt), workspace: "w")

        let decoded = try State.decoded(from: state.encoded())
        #expect(decoded.proposals(workspace: "w") == state.proposals(workspace: "w"))

        let old = try State.decoded(from: Data("""
        {"workspaces": {"w": {"processedIssueIds": [], "lastPollTimestamp": "2024-01-01T00:00:00Z"}}}
        """.utf8))
        #expect(old.proposals(workspace: "w").isEmpty)
    }

    @Test("Targets and tagged IDs keep a plain JSON form in the state file")
    func targetFormat() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let target = ProposalTarget.document("d1", name: "Plan")
        #expect(String(decoding: try encoder.encode(target), as: UTF8.self) == #"{"id":"d1","kind":"document","name":"Plan"}"#)
        #expect(try JSONDecoder().decode(ProposalTarget.self, from: encoder.encode(target)) == target)

        let payload = ProposalPayload.addRelation(relatedIssueId: "i2", type: .blocks)
        let json = String(decoding: try encoder.encode(payload), as: UTF8.self)
        #expect(json.contains(#""relatedIssueId":"i2""#))
    }

    @Test("Rejecting needs a pending proposal")
    func rejectOnlyPending() {
        var state = State()
        var applied = Proposal(newIssue("New"), trust: .auto, id: "p1")
        applied.status = .applied
        state.recordProposal(applied, workspace: "w")
        let rejectedApplied = state.rejectProposal(id: "p1", reason: nil, workspace: "w")
        let rejectedMissing = state.rejectProposal(id: "missing", reason: nil, workspace: "w")
        #expect(!rejectedApplied)
        #expect(!rejectedMissing)
    }

    @Test("The listing shows pending proposals, then recent ones, with diffs")
    func listing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = Proposal(
            draft(.editIssue(oldText: "one\ntwo", newText: "one\nthree"), target: .issue("i1", name: "SPL-1")),
            trust: .review, id: "aaaaaaaa-1", now: now.addingTimeInterval(-60)
        )
        var applied = Proposal(newIssue("Applied"), trust: .auto, id: "bbbbbbbb-2", now: now.addingTimeInterval(-120))
        applied.status = .applied
        applied.decidedAt = now.addingTimeInterval(-100)
        var old = Proposal(newIssue("Old"), trust: .auto, id: "cccccccc-3", now: now.addingTimeInterval(-30 * 86400))
        old.status = .expired
        old.decidedAt = now.addingTimeInterval(-20 * 86400)

        let text = ProposalsCommand.rendered([old, applied, pending], workspace: "w", now: now)
        #expect(text.contains("  Pending (1)\n    aaaaaaaa  editIssue → issue SPL-1  [to be put in Linear]"))
        #expect(text.contains("      - two\n      + three"))
        #expect(text.contains("  Recent (1)\n    bbbbbbbb  createIssue → team team  [applied"))
        #expect(!text.contains("cccccccc"))
        #expect(ProposalsCommand.rendered([], workspace: "w") == "w\n  No proposals")
    }

    @Test("The line diff keeps, removes and adds lines")
    func lineDiff() {
        #expect(LineDiff.lines(from: "a\nb\nc", to: "a\nc\nd") == ["  a", "- b", "  c", "+ d"])
        #expect(LineDiff.lines(from: "", to: "x") == ["+ x"])
    }

    @Test("Sources link back to where a proposal came from")
    func sourceLine() {
        #expect(source.line == "Source: https://github.com/o/r/pull/7")
        #expect(ProposalSource(kind: .commitRange, value: "a..b", url: "https://github.com/o/r/compare/a...b").line
            == "Source: [commits a..b](https://github.com/o/r/compare/a...b)")
        #expect(ProposalSource(kind: .agentSession, value: "s1").line == "Source: agent session s1")
    }
}
