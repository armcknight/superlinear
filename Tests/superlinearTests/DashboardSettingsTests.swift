import Foundation
import Testing
@testable import superlinear

@Suite("Dashboard settings")
struct DashboardSettingsTests {
    /// A config file in a directory of its own, with a repository beside it.
    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("superlinear-settings-\(UUID().uuidString)")
        var file: URL { directory.appendingPathComponent("config.json") }
        var repo: String { directory.appendingPathComponent("repo").path }
        var settings: DashboardSettings { DashboardSettings(path: file.path, key: "secret") }
        var server: DashboardServer { DashboardServer(port: 7337, settings: settings) { Data() } }

        static let config = """
            {"future": {"x": 1.5}, "workspaces": [
              {"apiKey": "lin_one", "name": "one", "repoPath": "/gone", "custom": [1, 2]},
              {"name": "two", "apiKey": "lin_two", "repoPath": "/gone", "planning": {"enabled": true}}
            ]}
            """

        init(_ config: String = Fixture.config) throws {
            try FileManager.default.createDirectory(atPath: "\(repo)/.git", withIntermediateDirectories: true)
            try config.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func form() throws -> DashboardSettings.Form {
            try JSONDecoder().decode(DashboardSettings.Form.self, from: settings.form())
        }

        func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        /// Saves the workspaces, each a JSON object, over the current file.
        func save(_ workspaces: [String], sources: [Int?], top: String = "") throws {
            let config = try JSONDecoder().decode(
                JSONValue.self, from: Data("{\(top)\"workspaces\": [\(workspaces.joined(separator: ","))]}".utf8))
            try settings.save(JSONEncoder().encode(
                DashboardSettings.Edit(revision: form().revision, config: config, sources: sources)))
        }

        func refusal(_ workspaces: [String], sources: [Int?], top: String = "") throws -> String? {
            let before = try text()
            do {
                try save(workspaces, sources: sources, top: top)
                return nil
            } catch DashboardSettings.Refusal.invalid(let reason) {
                #expect(try text() == before)
                return reason
            }
        }
    }

    @Test("The page gets the config without the API keys")
    func noKeys() throws {
        let fixture = try Fixture()
        #expect(!String(decoding: try fixture.settings.form(), as: UTF8.self).contains("lin_"))
        #expect(try fixture.form().config["future"]?["x"] == .number(1.5))
    }

    @Test("The defaults the page shows are those that decoding uses")
    func defaults() throws {
        let required: [String: JSONValue] = ["name": .string("w"), "apiKey": .string("k"), "repoPath": .string("/r")]
        func decode(_ workspace: [String: JSONValue]) throws -> WorkspaceConfig {
            let config = JSONValue.object(["workspaces": .array([.object(workspace)])])
            return try Config.decoded(from: JSONEncoder().encode(config)).workspaces[0]
        }
        let defaults = DashboardSettings.workspaceDefaults
        #expect("\(try decode(required.merging(defaults) { $1 }))" == "\(try decode(required))")
        #expect(Set(defaults.keys).union(required.keys) == Set(WorkspaceConfig.CodingKeys.allCases.map(\.rawValue)))
    }

    @Test("A save keeps the keys it is not given, and keys this build does not know, in the documented order")
    func save() throws {
        let fixture = try Fixture()
        try fixture.save(
            [#"{"repoPath":"/gone","name":"renamed","apiKey":"lin_new"}"#,
             #"{"custom":[1,2],"name":"one","autonomy":{"mergePullRequest":"auto","createIssue":"auto"},"repoPath":"/gone"}"#],
            sources: [1, 0], top: #""future":{"x":1.5},"maxConcurrentAgents":5,"#)
        #expect(try fixture.text() == """
            {
              "maxConcurrentAgents": 5,
              "workspaces": [
                {
                  "name": "renamed",
                  "apiKey": "lin_new",
                  "repoPath": "/gone"
                },
                {
                  "name": "one",
                  "apiKey": "lin_one",
                  "repoPath": "/gone",
                  "autonomy": {
                    "createIssue": "auto",
                    "mergePullRequest": "auto"
                  },
                  "custom": [1, 2]
                }
              ],
              "future": {
                "x": 1.5
              }
            }

            """)
        #expect(try Config.load(from: fixture.file.path).workspaces.map(\.apiKey) == ["lin_new", "lin_one"])
    }

    @Test("A save keeps the file's permissions and a symbolic link to it, and leaves no other file")
    func file() throws {
        let fixture = try Fixture()
        let link = fixture.directory.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.file)
        let settings = DashboardSettings(path: link.path, key: "secret")
        let edit = DashboardSettings.Edit(
            revision: try fixture.form().revision,
            config: .object(["workspaces": .array([.object(["name": .string("one"), "repoPath": .string("/gone")])])]), sources: [0])
        try settings.save(JSONEncoder().encode(edit))
        #expect(try Config.load(from: fixture.file.path).workspaces.map(\.name) == ["one"])
        #expect(try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == fixture.file.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted() == ["config.json", "link.json", "repo"])
    }

    @Test("A save over a file that changed since the page read it is refused")
    func conflict() throws {
        let fixture = try Fixture()
        let edit = DashboardSettings.Edit(
            revision: try fixture.form().revision, config: .object(["workspaces": .array([])]), sources: [])
        let changed = Fixture.config + "\n"
        try changed.write(to: fixture.file, atomically: true, encoding: .utf8)
        #expect(throws: DashboardSettings.Refusal.changed) { try fixture.settings.save(JSONEncoder().encode(edit)) }
        #expect(try fixture.text() == changed)
    }

    @Test("A config the daemon could not use is refused, and the file stays", arguments: [
        (#""name":" ""#, "needs a name"),
        (#""name":"two""#, "Two workspaces"),
        (#""name":"one","apiKey":"""#, "API key"),
        (#""name":"one","repoPath":"/other""#, "no Git repository"),
        (#""name":"one","selection":"ready","readyStates":[]"#, "ready state"),
        (#""name":"one","readyStates":["Todo"]"#, "readyStates"),
        (#""name":"one","autonomy":{"mergePullRequest":"never"}"#, "mergePullRequest"),
        (#""name":"one","planning":{"specDocumentURL":"notes"}"#, "spec document"),
        (#""name":"one","pollIntervalSeconds":0"#, "pollIntervalSeconds must be"),
        (#""name":"one","pollIntervalSeconds":1.5"#, "a whole number"),
        (#""name":"one","maxStackDepth":0"#, "maxStackDepth must be"),
    ])
    func refusals(keys: String, reason: String) throws {
        let fixture = try Fixture()
        let repoPath = keys.contains("repoPath") ? "" : #","repoPath":"/gone""#
        let refusal = try fixture.refusal(["{\(keys)\(repoPath)}", #"{"name":"two","repoPath":"/gone"}"#], sources: [0, 1])
        #expect(try #require(refusal).contains(reason))
    }

    @Test("The last workspace cannot be removed, and a new one needs an API key and a repository")
    func addAndRemove() throws {
        let fixture = try Fixture()
        #expect(try fixture.refusal([], sources: [])?.contains("At least one") == true)
        #expect(try fixture.refusal([#"{"name":"n","repoPath":"/gone"}"#], sources: [nil])?.contains("apiKey") == true)
        #expect(try fixture.refusal([#"{"name":"n","apiKey":"k","repoPath":"/gone"}"#], sources: [nil])?.contains("no Git") == true)
        #expect(try fixture.refusal([#"{"name":"n","repoPath":"/gone"}"#], sources: [7])?.contains("unknown workspace") == true)
        try fixture.save([#"{"name":"n","apiKey":"k","repoPath":"\#(fixture.repo)"}"#], sources: [nil])
        #expect(try Config.load(from: fixture.file.path).workspaces.map(\.name) == ["n"])
    }

    @Test("A file that does not load is an error that says where")
    func brokenFile() async throws {
        let fixture = try Fixture(#"{"workspaces": [{"name": "w", "apiKey": "lin_secret"}]}"#)
        let response = await fixture.server.respond(to: "GET /api/settings HTTP/1.1\r\nHost: localhost:7337\r\nX-Superlinear-Key: secret")
        #expect(response.status == "422 Unprocessable Content")
        let text = String(decoding: response.body, as: UTF8.self)
        #expect(text.hasPrefix("workspaces[0].repoPath: "))
        #expect(!text.contains("lin_secret"))
    }

    @Test("The settings are read and saved only with the key")
    func key() async throws {
        let fixture = try Fixture()
        let server = fixture.server
        for method in ["GET", "PUT"] {
            for header in ["", "\r\nX-Superlinear-Key: wrong", "\r\nX-Superlinear-Key:"] {
                let response = await server.respond(to: "\(method) /api/settings HTTP/1.1\r\nHost: localhost:7337\(header)")
                #expect(response.status == "401 Unauthorized")
            }
        }
        let head = "/api/settings HTTP/1.1\r\nHost: localhost:7337\r\nX-Superlinear-Key: secret"
        #expect(await server.respond(to: "GET \(head)").status == "200 OK")
        #expect(await server.respond(to: "PUT \(head)", body: Data("{}".utf8)).status == "422 Unprocessable Content")
        #expect(await server.respond(to: "POST \(head)").status == "405 Method Not Allowed")
        #expect(await server.respond(to: "OPTIONS \(head)").status == "405 Method Not Allowed")
        #expect(await server.respond(to: "PUT / HTTP/1.1\r\nHost: localhost:7337").status == "405 Method Not Allowed")
        let stale = DashboardSettings.Edit(revision: "old", config: .object([:]), sources: [])
        #expect(await server.respond(to: "PUT \(head)", body: try JSONEncoder().encode(stale)).status == "409 Conflict")
        #expect(try fixture.text() == Fixture.config)
    }

    @Test("Each start of the command has a key of its own")
    func makeKey() {
        let keys = (0..<50).map { _ in DashboardSettings.makeKey() }
        #expect(Set(keys).count == 50)
        #expect(keys.allSatisfy { $0.count == 64 })
    }

    @Test("A body's length is known only from one Content-Length")
    func bodyLength() {
        #expect(DashboardServer.bodyLength("GET / HTTP/1.1") == 0)
        #expect(DashboardServer.bodyLength("PUT / HTTP/1.1\r\ncontent-length: 12") == 12)
        for header in ["Content-Length: -1", "Content-Length: x", "Content-Length: 1\r\nContent-Length: 2", "Transfer-Encoding: chunked"] {
            #expect(DashboardServer.bodyLength("PUT / HTTP/1.1\r\n\(header)") == nil)
        }
    }

    @Test("The page has a control for each key of a workspace, and a name for each kind of autonomy")
    func controls() {
        for key in WorkspaceConfig.CodingKeys.allCases {
            #expect(DashboardSettingsPage.html.contains("  \(key.rawValue): entry => "))
        }
        for key in DashboardSettings.autonomyKeys {
            #expect(DashboardSettingsPage.html.contains(" \(key): \""))
        }
    }
}
