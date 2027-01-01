import CryptoKit
import Foundation

/// One item testers sent from TestFlight: feedback with screenshots and a
/// comment, or a crash report with an optional comment.
struct TestFlightFeedback: Sendable, Equatable {
    enum Kind: String, Sendable, Equatable {
        case screenshot, crash

        /// The App Store Connect API's resource type for the kind.
        var resourceType: String {
            switch self {
            case .screenshot: "betaFeedbackScreenshotSubmissions"
            case .crash: "betaFeedbackCrashSubmissions"
            }
        }
    }

    var id: String
    var kind: Kind
    /// The app in App Store Connect.
    var appId: String
    var createdAt: Date?
    var comment: String?
    var deviceModel: String?
    var osVersion: String?
    var devicePlatform: String?
    /// The build's number, `CFBundleVersion`.
    var buildNumber: String?
    var screenshots: [URL] = []

    /// The item in App Store Connect.
    ///
    /// App Store Connect documents no links to single feedback items: this is
    /// the app's TestFlight feedback page, with the item's kind and ID.
    var link: String {
        "https://appstoreconnect.apple.com/apps/\(appId)/testflight/\(kind == .crash ? "crashes" : "screenshots")/\(id)"
    }

    /// The comment without spaces at its ends, or nil when it has none.
    var trimmedComment: String? {
        let text = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// The device and its OS, such as `iPhone15,2 (iOS 18.1)`.
    var device: String? {
        guard let deviceModel else { return osVersion.map { "\(platformName) \($0)" } }
        return osVersion.map { "\(deviceModel) (\(platformName) \($0))" } ?? deviceModel
    }

    private var platformName: String {
        switch devicePlatform {
        case "IOS": "iOS"
        case "MAC_OS": "macOS"
        case "TV_OS": "tvOS"
        case "VISION_OS": "visionOS"
        case let other?: other
        case nil: "OS"
        }
    }

    static let titleLength = 80

    var title: String {
        let build = buildNumber.map { " in build \($0)" } ?? ""
        let prefix = kind == .crash ? "TestFlight crash\(build)" : "TestFlight feedback\(build)"
        if let comment = trimmedComment { return "\(prefix): \(Self.excerpt(comment))" }
        return prefix + (device.map { " on \($0)" } ?? "")
    }

    /// The first line of `text`, cut at a word to at most `titleLength`
    /// characters.
    static func excerpt(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        guard line.count > titleLength else { return line }
        let cut = line.prefix(titleLength - 1)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    func description(attachments: [ProposalAttachment]) -> String {
        var lines = [kind == .crash ? "A tester's app crashed in TestFlight." : "A tester sent feedback from TestFlight."]
        if let comment = trimmedComment {
            lines += ["", comment.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")]
        }
        lines.append("")
        if let buildNumber { lines.append("- Build: \(buildNumber)") }
        if let device { lines.append("- Device: \(device)") }
        if let createdAt { lines.append("- Sent: \(ISO8601DateFormatter().string(from: createdAt))") }
        lines.append("- In App Store Connect: \(link)")
        if !attachments.isEmpty {
            lines += ["", "Attached: \(attachments.map(\.title).joined(separator: ", "))."]
        }
        return lines.joined(separator: "\n")
    }

    /// The proposal of a new issue for it, in `teamId`, with `attachments`
    /// to attach once the issue is created.
    func draft(teamId: LinearTeam.ID, attachments: [ProposalAttachment]) -> ProposalDraft {
        ProposalDraft(
            payload: .createIssue(
                teamId: teamId, projectId: nil, title: title, description: description(attachments: attachments),
                relatedIssueId: nil
            ),
            target: .team(teamId),
            reason: kind == .crash ? "A tester's app crashed in TestFlight" : "A tester sent feedback from TestFlight",
            source: ProposalSource(kind: .testFlight, value: link),
            attachments: attachments.isEmpty ? nil : attachments
        )
    }
}

// MARK: - The App Store Connect API's answers

/// A page of the App Store Connect API's answer, in the JSON:API form.
struct AppStoreConnectPage: Decodable, Sendable {
    struct Resource: Decodable, Sendable {
        var id: String
        var type: String
        var attributes: Attributes?
        var relationships: Relationships?
    }

    struct Attributes: Decodable, Sendable {
        var createdDate: String?
        var comment: String?
        var deviceModel: String?
        var osVersion: String?
        var devicePlatform: String?
        var screenshots: [Screenshot]?
        /// A build's number.
        var version: String?
        /// A crash log's text.
        var logText: String?
        var bundleId: String?
    }

    struct Screenshot: Decodable, Sendable {
        var url: String?
        var width: Int?
        var height: Int?
    }

    struct Relationships: Decodable, Sendable {
        var build: Relationship?
    }

    struct Relationship: Decodable, Sendable {
        struct Linkage: Decodable, Sendable {
            var id: String
            var type: String
        }

        var data: Linkage?
    }

    struct Links: Decodable, Sendable {
        var next: String?
    }

    var data: [Resource]
    var included: [Resource]?
    var links: Links?

    private enum CodingKeys: String, CodingKey {
        case data, included, links
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A single resource, such as a crash log, is an object.
        if let many = try? container.decode([Resource].self, forKey: .data) {
            data = many
        } else {
            data = [try container.decode(Resource.self, forKey: .data)]
        }
        included = try container.decodeIfPresent([Resource].self, forKey: .included)
        links = try container.decodeIfPresent(Links.self, forKey: .links)
    }

    /// The feedback on the page, of `kind`, with each build's number from
    /// the included builds.
    func feedback(kind: TestFlightFeedback.Kind, appId: String) -> [TestFlightFeedback] {
        let builds = Dictionary(
            (included ?? []).filter { $0.type == "builds" }.map { ($0.id, $0.attributes?.version) },
            uniquingKeysWith: { a, _ in a })
        return data.filter { $0.type == kind.resourceType }.map { resource in
            let attributes = resource.attributes
            let buildId = resource.relationships?.build?.data?.id
            return TestFlightFeedback(
                id: resource.id, kind: kind, appId: appId,
                createdAt: attributes?.createdDate.flatMap(Self.date),
                comment: attributes?.comment, deviceModel: attributes?.deviceModel, osVersion: attributes?.osVersion,
                devicePlatform: attributes?.devicePlatform,
                buildNumber: buildId.flatMap { builds[$0] ?? nil },
                screenshots: (attributes?.screenshots ?? []).compactMap { $0.url.flatMap(URL.init(string:)) }
            )
        }
    }

    static func decoded(from data: Data) throws -> AppStoreConnectPage {
        try JSONDecoder().decode(AppStoreConnectPage.self, from: data)
    }

    /// App Store Connect's dates, with or without fractions of a second.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

// MARK: - The key and its token

/// An App Store Connect team key: the one the owner's Mac keeps in the
/// Keychain for uploads, with the App Manager role.
struct AppStoreConnectKey: Sendable {
    /// The Keychain items templatr's `apple-app` component names for it.
    static let keyIdItem = "templatr.asc.key-id"
    static let issuerIdItem = "templatr.asc.issuer-id"
    static let privateKeyItem = "templatr.asc.key-p8-base64"

    var keyId: String
    var issuerId: String
    var privateKey: P256.Signing.PrivateKey

    /// The key from its `.p8` file's contents, base64 encoded.
    init(keyId: String, issuerId: String, p8Base64: String) throws {
        self.keyId = keyId
        self.issuerId = issuerId
        let compact = p8Base64.filter { !$0.isWhitespace }
        guard let contents = Data(base64Encoded: compact) else { throw AppStoreConnectError.invalidKey }
        let text = String(decoding: contents, as: UTF8.self)
        if text.contains("-----BEGIN") {
            privateKey = try P256.Signing.PrivateKey(pemRepresentation: text)
        } else {
            privateKey = try P256.Signing.PrivateKey(derRepresentation: contents)
        }
    }

    init(keyId: String, issuerId: String, privateKey: P256.Signing.PrivateKey) {
        self.keyId = keyId
        self.issuerId = issuerId
        self.privateKey = privateKey
    }

    /// The key from the login Keychain. `read` returns an item's value, or
    /// nil when there is none.
    static func fromKeychain(read: (String) -> String? = Keychain.read) throws -> AppStoreConnectKey {
        let items = [keyIdItem, issuerIdItem, privateKeyItem]
        let values = items.map(read)
        let missing = zip(items, values).filter { $0.1?.isEmpty ?? true }.map(\.0)
        guard missing.isEmpty, let keyId = values[0], let issuerId = values[1], let p8 = values[2] else {
            throw AppStoreConnectError.missingKeychainItems(missing)
        }
        return try AppStoreConnectKey(keyId: keyId, issuerId: issuerId, p8Base64: p8)
    }

    /// How long a token lasts. App Store Connect refuses one of more than 20
    /// minutes.
    static let tokenLifetime: TimeInterval = 20 * 60

    /// A JSON Web Token for the API, signed with the key.
    func token(now: Date = Date()) throws -> String {
        let header: [String: Any] = ["alg": "ES256", "kid": keyId, "typ": "JWT"]
        let issued = Int(now.timeIntervalSince1970)
        let claims: [String: Any] = [
            "iss": issuerId, "iat": issued, "exp": issued + Int(Self.tokenLifetime), "aud": "appstoreconnect-v1",
        ]
        let signingInput = [header, claims]
            .map { try! JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
            .map(Self.base64URL)
            .joined(separator: ".")
        let signature = try privateKey.signature(for: Data(signingInput.utf8))
        return signingInput + "." + Self.base64URL(signature.rawRepresentation)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The login Keychain's generic passwords, as `security` reads them.
enum Keychain {
    static func read(_ service: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AppStoreConnectError: Error, CustomStringConvertible, Equatable {
    case missingKeychainItems([String])
    case invalidKey
    case noApp(bundleId: String)
    case status(Int, String)

    var description: String {
        switch self {
        case .missingKeychainItems(let items):
            "the App Store Connect key is not in the Keychain: no \(items.joined(separator: ", ")). Store it with templatr's `store-secrets`"
        case .invalidKey: "the App Store Connect key in the Keychain is not a valid .p8 file, base64 encoded"
        case .noApp(let bundleId): "App Store Connect has no app with the bundle ID \(bundleId)"
        case .status(let code, let body): "App Store Connect answered \(code): \(body)"
        }
    }
}

// MARK: - The client

/// Sends a request and returns the answer: `URLSession` for real, recorded
/// answers in tests.
typealias HTTPFetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// The reads of the App Store Connect API that TestFlight feedback needs.
struct AppStoreConnectClient: Sendable {
    static let base = "https://api.appstoreconnect.apple.com"
    /// The most items the API gives in one page.
    static let pageSize = 50
    /// The most pages read of each kind in one check.
    static let maxPages = 10

    let token: @Sendable () throws -> String
    let fetch: HTTPFetch

    init(key: AppStoreConnectKey, fetch: @escaping HTTPFetch = { try await URLSession.shared.data(for: $0) }) {
        self.token = { try key.token() }
        self.fetch = fetch
    }

    init(token: @escaping @Sendable () throws -> String, fetch: @escaping HTTPFetch) {
        self.token = token
        self.fetch = fetch
    }

    /// The ID of the app with the bundle ID.
    func appId(bundleId: String) async throws -> String {
        let page = try await page("/v1/apps", query: [
            URLQueryItem(name: "filter[bundleId]", value: bundleId), URLQueryItem(name: "fields[apps]", value: "bundleId"),
        ])
        // The filter also matches bundle IDs that start with this one.
        guard let app = page.data.first(where: { $0.attributes?.bundleId == bundleId }) ?? page.data.first else {
            throw AppStoreConnectError.noApp(bundleId: bundleId)
        }
        return app.id
    }

    /// The app's feedback of `kind` sent since `since`, newest first.
    func feedback(_ kind: TestFlightFeedback.Kind, appId: String, since: Date) async throws -> [TestFlightFeedback] {
        var url = try Self.url("/v1/apps/\(appId)/\(kind.resourceType)", query: [
            URLQueryItem(name: "sort", value: "-createdDate"),
            URLQueryItem(name: "include", value: "build"),
            URLQueryItem(name: "fields[builds]", value: "version"),
            URLQueryItem(name: "limit", value: "\(Self.pageSize)"),
        ])
        var found: [TestFlightFeedback] = []
        for _ in 0..<Self.maxPages {
            let page = try await page(url)
            let items = page.feedback(kind: kind, appId: appId)
            found += items.filter { ($0.createdAt ?? .distantFuture) >= since }
            // Newest first: a page that reaches back before `since` is the last.
            guard !items.contains(where: { ($0.createdAt ?? .distantFuture) < since }),
                  let next = page.links?.next.flatMap(URL.init(string:))
            else { break }
            url = next
        }
        return found
    }

    /// The crash log of a crash report, or nil when it has none.
    func crashLog(submissionId: String) async throws -> String? {
        do {
            let page = try await page("/v1/betaFeedbackCrashSubmissions/\(submissionId)/crashLog", query: [])
            return page.data.first?.attributes?.logText
        } catch AppStoreConnectError.status(404, _) {
            return nil
        }
    }

    /// The file at `url`, such as a screenshot, whose URL is signed already.
    func download(_ url: URL) async throws -> Data {
        let (data, response) = try await fetch(URLRequest(url: url))
        try Self.check(response, data: data)
        return data
    }

    private func page(_ path: String, query: [URLQueryItem]) async throws -> AppStoreConnectPage {
        try await page(try Self.url(path, query: query))
    }

    private func page(_ url: URL) async throws -> AppStoreConnectPage {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await fetch(request)
        try Self.check(response, data: data)
        return try AppStoreConnectPage.decoded(from: data)
    }

    static func url(_ path: String, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: base + path) else { throw URLError(.badURL) }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw URLError(.badURL) }
        return url
    }

    private static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw AppStoreConnectError.status(http.statusCode, String(String(decoding: data, as: UTF8.self).prefix(300)))
    }
}

// MARK: - Which workspaces, and when

/// `.templatr.toml` at a repository's root, as templatr writes it: the
/// components the project uses and their inputs.
enum TemplatrRecord {
    static let fileName = ".templatr.toml"
    static let appleApp = "apple-app"

    /// The bundle ID of the project's `apple-app` component, or nil when the
    /// repository has none.
    static func appleAppBundleId(repoPath: String) -> String? {
        let path = "\(NSString(string: repoPath).expandingTildeInPath)/\(fileName)"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return appleAppBundleId(toml: text)
    }

    /// The `bundle_id` in the `[components.apple-app.inputs]` table.
    static func appleAppBundleId(toml: String) -> String? {
        var table = ""
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                table = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    .replacingOccurrences(of: "\"", with: "")
                continue
            }
            guard table == "components.\(appleApp).inputs",
                  let equals = line.firstIndex(of: "="),
                  line[..<equals].trimmingCharacters(in: .whitespaces) == "bundle_id"
            else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard value.count >= 2, let quote = value.first, quote == "\"" || quote == "'",
                  let end = value.dropFirst().firstIndex(of: quote)
            else { return nil }
            let bundleId = String(value[value.index(after: value.startIndex)..<end])
            return bundleId.isEmpty ? nil : bundleId
        }
        return nil
    }
}

/// What the daily check of a workspace's TestFlight feedback has done: when
/// it last ran, and the items it has read, so that each is read once.
struct TestFlightCheck: Codable, Sendable, Equatable {
    /// How often it runs.
    static let interval: TimeInterval = 24 * 60 * 60
    /// How soon a failed check runs again.
    static let retryInterval: TimeInterval = 60 * 60
    /// How far back the first check looks.
    static let firstLookback: TimeInterval = 7 * 24 * 60 * 60
    /// How far before the last check each check looks, for items App Store
    /// Connect listed late.
    static let overlap: TimeInterval = 24 * 60 * 60

    /// The last check that read App Store Connect to the end.
    var checkedAt: Date?
    /// The last check, whatever became of it.
    var attemptedAt: Date?
    /// Why the last check failed, if it did.
    var error: String?
    /// The items read, by ID, with when each was sent.
    var seen: [String: Date] = [:]

    func isDue(now: Date) -> Bool {
        guard let attemptedAt else { return true }
        return now.timeIntervalSince(attemptedAt) >= (error == nil ? Self.interval : Self.retryInterval)
    }

    /// The oldest item the check reads.
    func since(now: Date) -> Date {
        (checkedAt ?? now.addingTimeInterval(-Self.firstLookback + Self.overlap)).addingTimeInterval(-Self.overlap)
    }

    /// The check after a failure.
    func failed(_ error: String, now: Date) -> TestFlightCheck {
        var check = self
        check.attemptedAt = now
        check.error = error
        return check
    }

    /// The check after one that read everything since `since`, with the
    /// items older than that forgotten, as no later check reads them.
    func succeeded(since: Date, now: Date) -> TestFlightCheck {
        var check = self
        check.attemptedAt = now
        check.checkedAt = now
        check.error = nil
        check.seen = seen.filter { $0.value >= since.addingTimeInterval(-Self.overlap) }
        return check
    }
}

/// Where an item's screenshots and crash log wait until its issue is
/// created, under `~/.local/share/superlinear/testflight/`.
enum TestFlightFiles {
    /// How long they are kept: past the longest a proposal waits for review.
    static let retention: TimeInterval = 60 * 24 * 60 * 60

    static func root(home: String = Paths.home) -> URL {
        URL(fileURLWithPath: "\(home)/.local/share/superlinear/testflight")
    }

    static func directory(workspace: String, feedbackId: String, home: String = Paths.home) -> URL {
        root(home: home).appendingPathComponent(safe(workspace)).appendingPathComponent(safe(feedbackId))
    }

    /// Writes `data` as `name` in the item's directory and returns it as an
    /// attachment.
    static func store(
        _ data: Data, name: String, title: String, contentType: String, workspace: String, feedbackId: String,
        home: String = Paths.home
    ) throws -> ProposalAttachment {
        let directory = directory(workspace: workspace, feedbackId: feedbackId, home: home)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return ProposalAttachment(path: url.path, title: title, contentType: contentType)
    }

    /// Removes the items' directories older than `retention`.
    static func prune(now: Date, home: String = Paths.home) {
        let manager = FileManager.default
        let workspaces = (try? manager.contentsOfDirectory(at: root(home: home), includingPropertiesForKeys: nil)) ?? []
        for workspace in workspaces {
            let items = (try? manager.contentsOfDirectory(at: workspace, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in items {
                let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < now.addingTimeInterval(-retention) { try? manager.removeItem(at: item) }
            }
        }
    }

    /// The content type of a screenshot at `url`, from its extension.
    static func imageType(_ url: URL) -> (ext: String, contentType: String) {
        switch url.pathExtension.lowercased() {
        case "png": ("png", "image/png")
        case "heic": ("heic", "image/heic")
        default: ("jpg", "image/jpeg")
        }
    }

    private static func safe(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "-" })
    }
}

/// The files of an item to attach to its issue: its screenshots, or its
/// crash log.
enum TestFlightAttachments {
    /// The item's files, downloaded now, as screenshot URLs expire. A file
    /// that could not be downloaded is left out, and said so.
    static func fetch(_ item: TestFlightFeedback, client: AppStoreConnectClient, workspace: String, home: String = Paths.home) async -> [ProposalAttachment] {
        var attachments: [ProposalAttachment] = []
        switch item.kind {
        case .screenshot:
            for (index, url) in item.screenshots.enumerated() {
                let type = TestFlightFiles.imageType(url)
                do {
                    let data = try await client.download(url)
                    attachments.append(try TestFlightFiles.store(
                        data, name: "screenshot-\(index + 1).\(type.ext)", title: "Screenshot \(index + 1)",
                        contentType: type.contentType, workspace: workspace, feedbackId: item.id, home: home))
                } catch {
                    print("[\(workspace)] Could not download screenshot \(index + 1) of TestFlight feedback \(item.id): \(error)")
                }
            }
        case .crash:
            do {
                if let log = try await client.crashLog(submissionId: item.id) {
                    attachments.append(try TestFlightFiles.store(
                        Data(log.utf8), name: "crash.log", title: "Crash log", contentType: "text/plain",
                        workspace: workspace, feedbackId: item.id, home: home))
                }
            } catch {
                print("[\(workspace)] Could not download the crash log of TestFlight crash \(item.id): \(error)")
            }
        }
        return attachments
    }
}
