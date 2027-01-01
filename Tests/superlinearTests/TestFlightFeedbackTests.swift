import CryptoKit
import Foundation
import Testing
@testable import superlinear

// Recorded App Store Connect answers, with the testers' details replaced.

private let appsResponse = """
    {
      "data": [
        {"type": "apps", "id": "6450000001", "attributes": {"bundleId": "io.mcknight.babysittr.widgets"},
         "links": {"self": "https://api.appstoreconnect.apple.com/v1/apps/6450000001"}},
        {"type": "apps", "id": "6450000000", "attributes": {"bundleId": "io.mcknight.babysittr"},
         "links": {"self": "https://api.appstoreconnect.apple.com/v1/apps/6450000000"}}
      ],
      "links": {"self": "https://api.appstoreconnect.apple.com/v1/apps?filter%5BbundleId%5D=io.mcknight.babysittr"},
      "meta": {"paging": {"total": 2, "limit": 50}}
    }
    """

private let screenshotsPage1 = """
    {
      "data": [
        {
          "type": "betaFeedbackScreenshotSubmissions",
          "id": "AOlBvYkZJkNnU0mB2l3pw7o",
          "attributes": {
            "createdDate": "2027-01-14T18:22:05.123-08:00",
            "comment": "The nap timer stops when I lock the phone.\\nIt happened twice today.",
            "email": "tester@example.com",
            "deviceModel": "iPhone15,2",
            "osVersion": "18.2",
            "locale": "en-US",
            "timeZone": "America/Los_Angeles",
            "architecture": "arm64e",
            "connectionType": "WIFI",
            "pairedAppleWatch": null,
            "appUptimeInMilliseconds": 812345,
            "diskBytesAvailable": 51234567890,
            "diskBytesTotal": 127989493760,
            "batteryPercentage": 64,
            "screenWidthInPoints": 393,
            "screenHeightInPoints": 852,
            "appPlatform": "IOS",
            "devicePlatform": "IOS",
            "deviceFamily": "IPHONE",
            "buildBundleId": "io.mcknight.babysittr",
            "screenshots": [
              {"url": "https://tf-feedback.itunes.apple.com/eimg/abc/1.jpg?sig=x", "width": 1179, "height": 2556,
               "expirationDate": "2027-01-15T18:22:05Z"},
              {"url": "https://tf-feedback.itunes.apple.com/eimg/abc/2.png?sig=y", "width": 1179, "height": 2556,
               "expirationDate": "2027-01-15T18:22:05Z"}
            ]
          },
          "relationships": {
            "build": {"data": {"type": "builds", "id": "b-42"}},
            "tester": {"data": {"type": "betaTesters", "id": "t-1"}}
          }
        },
        {
          "type": "betaFeedbackScreenshotSubmissions",
          "id": "AKr3QmE2Xq",
          "attributes": {
            "createdDate": "2027-01-12T09:00:00Z",
            "comment": "",
            "deviceModel": "iPad14,1",
            "osVersion": "18.1",
            "devicePlatform": "IOS",
            "screenshots": []
          },
          "relationships": {"build": {"data": {"type": "builds", "id": "b-41"}}}
        }
      ],
      "included": [
        {"type": "builds", "id": "b-42", "attributes": {"version": "42"}},
        {"type": "builds", "id": "b-41", "attributes": {"version": "41"}}
      ],
      "links": {
        "self": "https://api.appstoreconnect.apple.com/v1/apps/6450000000/betaFeedbackScreenshotSubmissions",
        "next": "https://api.appstoreconnect.apple.com/v1/apps/6450000000/betaFeedbackScreenshotSubmissions?cursor=Mg"
      },
      "meta": {"paging": {"total": 3, "limit": 2}}
    }
    """

private let screenshotsPage2 = """
    {
      "data": [
        {
          "type": "betaFeedbackScreenshotSubmissions",
          "id": "OLD",
          "attributes": {"createdDate": "2026-12-01T09:00:00Z", "comment": "Old feedback"},
          "relationships": {"build": {"data": {"type": "builds", "id": "b-30"}}}
        }
      ],
      "included": [{"type": "builds", "id": "b-30", "attributes": {"version": "30"}}],
      "links": {"self": "https://api.appstoreconnect.apple.com/v1/apps/6450000000/betaFeedbackScreenshotSubmissions?cursor=Mg"}
    }
    """

private let crashesPage = """
    {
      "data": [
        {
          "type": "betaFeedbackCrashSubmissions",
          "id": "ACrash1",
          "attributes": {
            "createdDate": "2027-01-13T07:45:00Z",
            "comment": "Crashed when I opened the history.",
            "deviceModel": "iPhone16,1",
            "osVersion": "18.2.1",
            "appPlatform": "IOS",
            "devicePlatform": "IOS",
            "deviceFamily": "IPHONE",
            "buildBundleId": "io.mcknight.babysittr"
          },
          "relationships": {
            "crashLog": {"links": {"related": "https://api.appstoreconnect.apple.com/v1/betaFeedbackCrashSubmissions/ACrash1/crashLog"}},
            "build": {"data": {"type": "builds", "id": "b-42"}}
          }
        },
        {
          "type": "betaFeedbackCrashSubmissions",
          "id": "ACrash2",
          "attributes": {"createdDate": "2027-01-13T08:00:00Z", "deviceModel": "iPhone16,1", "osVersion": "18.2.1", "devicePlatform": "IOS"},
          "relationships": {"build": {"data": {"type": "builds", "id": "b-42"}}}
        }
      ],
      "included": [{"type": "builds", "id": "b-42", "attributes": {"version": "42"}}],
      "links": {"self": "https://api.appstoreconnect.apple.com/v1/apps/6450000000/betaFeedbackCrashSubmissions"}
    }
    """

private let crashLogResponse = """
    {
      "data": {
        "type": "betaCrashLogs",
        "id": "ACrash1",
        "attributes": {"logText": "Incident Identifier: 1A2B\\nException Type: EXC_BREAKPOINT (SIGTRAP)\\n"},
        "links": {"self": "https://api.appstoreconnect.apple.com/v1/betaCrashLogs/ACrash1"}
      },
      "links": {"self": "https://api.appstoreconnect.apple.com/v1/betaFeedbackCrashSubmissions/ACrash1/crashLog"}
    }
    """

/// Answers each request from recorded answers, by the URL's path and its
/// cursor, and records the requests.
private final class RecordedAPI: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    let answers: [String: (Int, String)]

    init(_ answers: [String: (Int, String)]) {
        self.answers = answers
    }

    var requests: [URLRequest] { lock.withLock { sent } }

    var fetch: HTTPFetch {
        { [self] request in
            lock.withLock { sent.append(request) }
            let url = request.url!
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
            let key = url.path + (cursor.map { "?cursor=\($0)" } ?? "")
            let (status, body) = answers[key] ?? answers[url.host ?? ""] ?? (404, #"{"errors":[{"status":"404"}]}"#)
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private func client(_ api: RecordedAPI) -> AppStoreConnectClient {
    AppStoreConnectClient(token: { "token" }, fetch: api.fetch)
}

private let recorded: [String: (Int, String)] = [
    "/v1/apps": (200, appsResponse),
    "/v1/apps/6450000000/betaFeedbackScreenshotSubmissions": (200, screenshotsPage1),
    "/v1/apps/6450000000/betaFeedbackScreenshotSubmissions?cursor=Mg": (200, screenshotsPage2),
    "/v1/apps/6450000000/betaFeedbackCrashSubmissions": (200, crashesPage),
    "/v1/betaFeedbackCrashSubmissions/ACrash1/crashLog": (200, crashLogResponse),
    "tf-feedback.itunes.apple.com": (200, "image bytes"),
]

private func date(_ text: String) -> Date { AppStoreConnectPage.date(text)! }

private func scratch() -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("testflight-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
}

@Suite("TestFlight feedback")
struct TestFlightFeedbackTests {
    @Test("Screenshot feedback is read with its build number, device, OS, comment and screenshots")
    func screenshots() async throws {
        let api = RecordedAPI(recorded)
        let items = try await client(api).feedback(.screenshot, appId: "6450000000", since: date("2027-01-10T00:00:00Z"))
        #expect(items.map(\.id) == ["AOlBvYkZJkNnU0mB2l3pw7o", "AKr3QmE2Xq"])
        let first = items[0]
        #expect(first.kind == .screenshot)
        #expect(first.buildNumber == "42")
        #expect(first.device == "iPhone15,2 (iOS 18.2)")
        #expect(first.comment == "The nap timer stops when I lock the phone.\nIt happened twice today.")
        #expect(first.createdAt == date("2027-01-15T02:22:05.123Z"))
        #expect(first.screenshots.map(\.lastPathComponent) == ["1.jpg", "2.png"])
        #expect(items[1].buildNumber == "41")
        #expect(items[1].trimmedComment == nil)

        // The second page reaches back before `since`, so no third is asked for.
        let paths = api.requests.map { $0.url!.absoluteString }
        #expect(paths.count == 2)
        #expect(paths[0].contains("sort=-createdDate"))
        #expect(paths[0].contains("include=build"))
        #expect(paths[1].hasSuffix("cursor=Mg"))
        #expect(api.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token" })
    }

    @Test("A page that reaches back before the last check ends the read, and older items are left out")
    func olderItems() async throws {
        let items = try await client(RecordedAPI(recorded))
            .feedback(.screenshot, appId: "6450000000", since: date("2027-01-13T00:00:00Z"))
        #expect(items.map(\.id) == ["AOlBvYkZJkNnU0mB2l3pw7o"])
    }

    @Test("Crash reports are read with their build numbers, and their crash logs")
    func crashes() async throws {
        let asc = client(RecordedAPI(recorded))
        let items = try await asc.feedback(.crash, appId: "6450000000", since: date("2027-01-10T00:00:00Z"))
        #expect(items.map(\.id) == ["ACrash1", "ACrash2"])
        #expect(items.allSatisfy { $0.kind == .crash && $0.buildNumber == "42" })
        #expect(items[0].device == "iPhone16,1 (iOS 18.2.1)")
        #expect(try await asc.crashLog(submissionId: "ACrash1")?.hasPrefix("Incident Identifier: 1A2B") == true)
        #expect(try await asc.crashLog(submissionId: "ACrash2") == nil)
    }

    @Test("The app is found by its exact bundle ID")
    func app() async throws {
        let api = RecordedAPI(recorded)
        #expect(try await client(api).appId(bundleId: "io.mcknight.babysittr") == "6450000000")
        #expect(api.requests[0].url!.absoluteString.contains("filter%5BbundleId%5D=io.mcknight.babysittr")
            || api.requests[0].url!.absoluteString.contains("filter[bundleId]=io.mcknight.babysittr"))
    }

    @Test("An error answer says its status")
    func errorAnswer() async throws {
        let api = RecordedAPI(["/v1/apps": (401, #"{"errors":[{"status":"401","code":"NOT_AUTHORIZED"}]}"#)])
        await #expect(throws: AppStoreConnectError.self) { try await client(api).appId(bundleId: "io.mcknight.babysittr") }
    }

    @Test("Feedback becomes a new issue with the build, device, OS, comment and a link to App Store Connect")
    func feedbackDraft() throws {
        let item = TestFlightFeedback(
            id: "AOlBvYkZJkNnU0mB2l3pw7o", kind: .screenshot, appId: "6450000000", createdAt: date("2027-01-15T02:22:05Z"),
            comment: "The nap timer stops when I lock the phone.\nIt happened twice today.", deviceModel: "iPhone15,2",
            osVersion: "18.2", devicePlatform: "IOS", buildNumber: "42")
        let attachment = ProposalAttachment(path: "/tmp/screenshot-1.jpg", title: "Screenshot 1", contentType: "image/jpeg")
        let draft = item.draft(teamId: "team", attachments: [attachment])
        guard case .createIssue(let teamId, _, let title, let description, let related) = draft.payload else {
            Issue.record("Expected a new issue, got \(draft.payload)")
            return
        }
        #expect(teamId == "team")
        #expect(related == nil)
        #expect(title == "TestFlight feedback in build 42: The nap timer stops when I lock the phone.")
        #expect(description.contains("> The nap timer stops when I lock the phone.\n> It happened twice today."))
        #expect(description.contains("- Build: 42"))
        #expect(description.contains("- Device: iPhone15,2 (iOS 18.2)"))
        #expect(description.contains(item.link))
        #expect(description.contains("Attached: Screenshot 1."))
        #expect(draft.source.kind == .testFlight)
        #expect(draft.source.link == item.link)
        #expect(draft.source.line == "Source: [TestFlight feedback](\(item.link))")
        #expect(draft.attachments == [attachment])
    }

    @Test("A crash with no comment is named by its build and device")
    func crashTitle() {
        let item = TestFlightFeedback(
            id: "ACrash2", kind: .crash, appId: "6450000000", deviceModel: "iPhone16,1", osVersion: "18.2.1",
            devicePlatform: "IOS", buildNumber: "42")
        #expect(item.title == "TestFlight crash in build 42 on iPhone16,1 (iOS 18.2.1)")
        #expect(item.draft(teamId: "team", attachments: []).attachments == nil)
    }

    @Test("A long comment is cut at a word for the title")
    func longTitle() {
        let text = String(repeating: "word ", count: 40)
        let excerpt = TestFlightFeedback.excerpt(text)
        #expect(excerpt.count <= TestFlightFeedback.titleLength)
        #expect(excerpt.hasSuffix("word…"))
    }

    @Test("Screenshots and crash logs are downloaded to attach to the issue")
    func attachments() async throws {
        let home = scratch()
        let asc = client(RecordedAPI(recorded))
        let screenshots = try await asc.feedback(.screenshot, appId: "6450000000", since: date("2027-01-14T00:00:00Z"))
        let files = await TestFlightAttachments.fetch(screenshots[0], client: asc, workspace: "babysittr", home: home)
        #expect(files.map(\.title) == ["Screenshot 1", "Screenshot 2"])
        #expect(files.map(\.contentType) == ["image/jpeg", "image/png"])
        #expect(try String(contentsOfFile: files[0].path, encoding: .utf8) == "image bytes")

        let crashes = try await asc.feedback(.crash, appId: "6450000000", since: date("2027-01-10T00:00:00Z"))
        let log = await TestFlightAttachments.fetch(crashes[0], client: asc, workspace: "babysittr", home: home)
        #expect(log.map(\.title) == ["Crash log"])
        #expect(try String(contentsOfFile: log[0].path, encoding: .utf8).contains("EXC_BREAKPOINT"))
        #expect(await TestFlightAttachments.fetch(crashes[1], client: asc, workspace: "babysittr", home: home).isEmpty)
    }

    @Test("The token is signed with the key, for App Store Connect, for 20 minutes")
    func token() throws {
        let privateKey = P256.Signing.PrivateKey()
        let p8 = Data(privateKey.pemRepresentation.utf8).base64EncodedString()
        let key = try AppStoreConnectKey(keyId: "KEY123", issuerId: "issuer-uuid", p8Base64: p8)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parts = try key.token(now: now).split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        func decoded(_ part: String) -> Data {
            var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while text.count % 4 != 0 { text += "=" }
            return Data(base64Encoded: text)!
        }
        let header = try JSONSerialization.jsonObject(with: decoded(parts[0])) as! [String: Any]
        let claims = try JSONSerialization.jsonObject(with: decoded(parts[1])) as! [String: Any]
        #expect(header["alg"] as? String == "ES256")
        #expect(header["kid"] as? String == "KEY123")
        #expect(claims["iss"] as? String == "issuer-uuid")
        #expect(claims["aud"] as? String == "appstoreconnect-v1")
        #expect(claims["iat"] as? Int == 1_800_000_000)
        #expect(claims["exp"] as? Int == 1_800_001_200)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decoded(parts[2]))
        #expect(privateKey.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test("A key missing from the Keychain names the items")
    func missingKey() {
        let values = [AppStoreConnectKey.keyIdItem: "KEY123"]
        #expect(throws: AppStoreConnectError.missingKeychainItems([AppStoreConnectKey.issuerIdItem, AppStoreConnectKey.privateKeyItem])) {
            try AppStoreConnectKey.fromKeychain { values[$0] }
        }
    }
}

@Suite("TestFlight feedback check")
struct TestFlightCheckTests {
    @Test("The apple-app component's bundle ID is read from the templatr record")
    func bundleId() {
        let toml = """
            # The armcknight/templatr components this project uses.

            [components.apple-app]
            tag = "v3"

            [components.apple-app.inputs]
            app_name = "Bae Today"
            bundle_id = "io.mcknight.babysittr"

            [components.base.inputs]
            bundle_id = "not.this.one"
            """
        #expect(TemplatrRecord.appleAppBundleId(toml: toml) == "io.mcknight.babysittr")
        #expect(TemplatrRecord.appleAppBundleId(toml: "[components.base.inputs]\nbundle_id = \"x\"\n") == nil)
        #expect(TemplatrRecord.appleAppBundleId(toml: "") == nil)
    }

    @Test("The check runs daily, an hour after a failure")
    func due() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TestFlightCheck().isDue(now: now))
        let done = TestFlightCheck().succeeded(since: now, now: now)
        #expect(!done.isDue(now: now.addingTimeInterval(23 * 60 * 60)))
        #expect(done.isDue(now: now.addingTimeInterval(24 * 60 * 60)))
        let failed = done.failed("offline", now: now)
        #expect(!failed.isDue(now: now.addingTimeInterval(59 * 60)))
        #expect(failed.isDue(now: now.addingTimeInterval(60 * 60)))
        #expect(failed.checkedAt == now)
    }

    @Test("The first check looks back a week, and each later one to a day before the last")
    func since() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TestFlightCheck().since(now: now) == now.addingTimeInterval(-TestFlightCheck.firstLookback))
        let done = TestFlightCheck().succeeded(since: now, now: now)
        #expect(done.since(now: now.addingTimeInterval(1000)) == now.addingTimeInterval(-TestFlightCheck.overlap))
    }

    @Test("Items read are kept until no check reads back to them")
    func seen() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var check = TestFlightCheck()
        check.seen = ["new": now.addingTimeInterval(-60), "old": now.addingTimeInterval(-10 * 24 * 60 * 60)]
        let since = check.since(now: now)
        #expect(check.succeeded(since: since, now: now).seen.keys.sorted() == ["new"])
    }
}

/// Linear that records the files attached to the issues it creates.
private actor AttachingLinear: LinearWriting {
    var attached: [(LinearIssue.ID, ProposalAttachment)] = []

    func attachFile(issueId: LinearIssue.ID, attachment: ProposalAttachment) async throws {
        attached.append((issueId, attachment))
    }

    func editableIssue(id: LinearIssue.ID) async throws -> EditableIssue { throw LinearClientError.invalidResponse }
    func openIssues(like title: String, teamId: LinearTeam.ID) async throws -> [IssueMatch] { [] }
    func labelId(named name: String, teamId: LinearTeam.ID) async throws -> LinearLabel.ID { "label" }
    func createIssue(
        teamId: LinearTeam.ID, projectId: LinearProject.ID?, title: String, description: String,
        labelIds: [LinearLabel.ID], stateId: LinearState.ID?
    ) async throws -> CreatedIssue { CreatedIssue(id: "new", identifier: "NEW-1", url: nil, response: .null) }
    func updateIssueDescription(id: LinearIssue.ID, description: String) async throws -> JSONValue { .null }
    func closeIssue(id: LinearIssue.ID) async throws -> JSONValue { .null }
    func promoteIssue(id: LinearIssue.ID) async throws -> JSONValue { .null }
    func createRelation(issueId: LinearIssue.ID, relatedIssueId: LinearIssue.ID, type: LinearRelationType) async throws -> JSONValue { .null }
    func spec(of target: ProposalTarget) async throws -> SpecText { throw LinearClientError.invalidResponse }
    func updateSpec(of target: ProposalTarget, content: String) async throws -> JSONValue { .null }
    func postProjectUpdate(projectId: LinearProject.ID, body: String) async throws -> JSONValue { .null }
}

@Suite("TestFlight attachments")
struct TestFlightAttachmentTests {
    private let attachment = ProposalAttachment(path: "/tmp/crash.log", title: "Crash log", contentType: "text/plain")

    private func proposal() -> Proposal {
        let item = TestFlightFeedback(id: "ACrash1", kind: .crash, appId: "1", buildNumber: "42")
        return Proposal(item.draft(teamId: "team", attachments: [attachment]), trust: .auto)
    }

    @Test("A new issue applied at auto gets the proposal's files")
    func applied() async {
        let linear = AttachingLinear()
        let engine = ProposalEngine(
            workspace: "babysittr", autonomy: Autonomy(overrides: [.createIssue: .auto]), linear: linear,
            audit: AuditLog(directory: URL(fileURLWithPath: scratch())), duplicates: StubDuplicates())
        let result = await engine.apply(proposal())
        #expect(result.status == .applied)
        let attached = await linear.attached
        #expect(attached.map(\.0) == ["new"])
        #expect(attached.map(\.1) == [attachment])
    }

    @Test("A new issue put in Linear for review gets the proposal's files")
    func posted() async throws {
        let linear = AttachingLinear()
        let poster = ProposalPoster(linear: linear, specTeamId: { "team" }, specDocumentId: nil, specDocumentURL: nil, expiryDays: 7)
        let posted = try await poster.post(proposal(), now: Date())
        #expect(posted.proposal.post?.issueId == "new")
        #expect(await linear.attached.map(\.1) == [attachment])
    }

    @Test("Proposals keep their files in the state file")
    func coded() throws {
        let proposal = proposal()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Proposal.self, from: try encoder.encode(proposal))
        #expect(decoded.attachments == [attachment])
        #expect(decoded.source.kind == .testFlight)
    }
}
