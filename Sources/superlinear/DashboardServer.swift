import Foundation
import Network

/// The small HTTP server behind `superlinear dashboard`. It listens on the
/// loopback address only. Its one route that changes anything saves the config,
/// for a request with the settings' key.
struct DashboardServer: Sendable {
    struct Response: Sendable, Equatable {
        var status: String
        var contentType = "text/plain; charset=utf-8"
        var body: Data

        init(status: String, contentType: String = "text/plain; charset=utf-8", body: Data) {
            self.status = status
            self.contentType = contentType
            self.body = body
        }

        init(status: String, text: String) { self.init(status: status, body: Data(text.utf8)) }

        /// The response as sent. Each connection carries one.
        func encoded(omittingBody: Bool = false) -> Data {
            let headers = [
                "HTTP/1.1 \(status)",
                "Content-Type: \(contentType)",
                "Content-Length: \(body.count)",
                "Cache-Control: no-store",
                "X-Content-Type-Options: nosniff",
                "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; "
                    + "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
                "Connection: close",
            ]
            return Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8) + (omittingBody ? Data() : body)
        }
    }

    /// The most of a request's head that is read.
    static let maxRequestSize = 64 * 1024
    /// The most of a request's body that is read.
    static let maxBodySize = 1024 * 1024
    /// The header with the settings' key. A page on another site cannot send
    /// it: the browser asks this server first, which refuses.
    static let keyHeader = "x-superlinear-key"
    /// How long a connection may last.
    static let timeout: TimeInterval = 30

    let port: UInt16
    /// The config the settings page edits.
    let settings: DashboardSettings
    /// The dashboard as JSON.
    let snapshot: @Sendable () async throws -> Data

    /// The values of the header `name`, in lower case, in a request's head.
    private static func values(of name: String, in head: String) -> [String] {
        head.components(separatedBy: "\r\n").dropFirst().compactMap { line in
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name else { return nil }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }

    /// The length of the body that follows `head`; nil when it is not clear.
    static func bodyLength(_ head: String) -> Int? {
        guard values(of: "transfer-encoding", in: head).isEmpty else { return nil }
        let lengths = values(of: "content-length", in: head)
        if lengths.isEmpty { return 0 }
        guard lengths.count == 1, let length = Int(lengths[0]), length >= 0 else { return nil }
        return length
    }

    /// Answers a request, given its request line and headers, and its body.
    func respond(to head: String, body: Data = Data()) async -> Response {
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[2].hasPrefix("HTTP/1.") else { return Response(status: "400 Bad Request", text: "Bad request\n") }
        // A page on another site can point its own name at 127.0.0.1 and read
        // the answers. Such a request has that name as its host.
        let hosts = Self.values(of: "host", in: head).map { $0.lowercased() }
        guard hosts.count == 1, ["127.0.0.1:\(port)", "localhost:\(port)"].contains(hosts[0])
            || (port == 80 && ["127.0.0.1", "localhost"].contains(hosts[0]))
        else { return Response(status: "403 Forbidden", text: "Unknown host\n") }
        let route = request[1].split(separator: "?", omittingEmptySubsequences: false).first
        guard ["GET", "HEAD"].contains(request[0]) || (request[0] == "PUT" && route == "/api/settings") else {
            return Response(status: "405 Method Not Allowed", text: "Read only\n")
        }

        switch route {
        case "/":
            return Response(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(DashboardPage.html.utf8))
        case "/api/dashboard":
            do {
                return Response(status: "200 OK", contentType: "application/json", body: try await snapshot())
            } catch {
                return Response(status: "500 Internal Server Error", text: "Could not read the dashboard's data: \(error)\n")
            }
        case "/settings":
            return Response(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(DashboardSettingsPage.html.utf8))
        case "/api/settings":
            guard Self.values(of: Self.keyHeader, in: head) == [settings.key] else {
                return Response(status: "401 Unauthorized", text: "The settings need the address that superlinear dashboard printed when it started.\n")
            }
            do {
                if request[0] == "PUT" { try settings.save(body) }
                return Response(status: "200 OK", contentType: "application/json", body: try settings.form())
            } catch DashboardSettings.Refusal.changed {
                return Response(status: "409 Conflict", text: "The config file changed since this page read it. Nothing was saved.\n")
            } catch DashboardSettings.Refusal.invalid(let reason) {
                return Response(status: "422 Unprocessable Content", text: "\(reason)\n")
            } catch {
                return Response(status: "500 Internal Server Error", text: "\(error.localizedDescription)\n")
            }
        default:
            return Response(status: "404 Not Found", text: "Not found\n")
        }
    }

    /// Listens until the listener fails, which it throws. Calls `ready` once
    /// it accepts connections.
    func run(ready: @escaping @Sendable () -> Void) async throws {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "superlinear.dashboard")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + Self.timeout) { connection.cancel() }
            receive(on: connection, buffer: Data())
        }
        defer { listener.cancel() }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
            listener.start(queue: queue)
        }
        for await state in states {
            switch state {
            case .ready: ready()
            // A port in use leaves the listener waiting for it.
            case .failed(let error), .waiting(let error): throw error
            case .cancelled: return
            default: break
            }
        }
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestSize) { data, _, isComplete, error in
            let buffer = buffer + (data ?? Data())
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let received = buffer.distance(from: end.upperBound, to: buffer.endIndex)
                guard let length = Self.bodyLength(head) else {
                    return send(Response(status: "411 Length Required", text: "Length required\n").encoded(), on: connection)
                }
                guard length <= Self.maxBodySize else {
                    return send(Response(status: "413 Content Too Large", text: "Request too large\n").encoded(), on: connection)
                }
                if received < length {
                    // Half a body is not an answerable request.
                    return isComplete || error != nil ? connection.cancel() : receive(on: connection, buffer: buffer)
                }
                let body = Data(buffer[end.upperBound...].prefix(length))
                Task {
                    let response = await respond(to: head, body: body)
                    send(response.encoded(omittingBody: head.hasPrefix("HEAD ")), on: connection)
                }
            } else if isComplete || error != nil {
                connection.cancel()
            } else if buffer.count > Self.maxRequestSize {
                send(Response(status: "431 Request Header Fields Too Large", text: "Request too large\n").encoded(), on: connection)
            } else {
                receive(on: connection, buffer: buffer)
            }
        }
    }

    private func send(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
