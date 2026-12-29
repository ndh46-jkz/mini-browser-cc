import Foundation
import Network

// The worker serves only its static HTML. The diagnostic supplies its own
// synthetic routes. Neither caller proxies media requests through this server.
@MainActor
final class CCCLBLoopbackServer {
    struct Response {
        let body: Data
        let mime: String
    }

    private let listener: NWListener
    private let routes: [String: Response]
    private let allowsCORS: Bool
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false
    private(set) var ready = false

    var root: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(routes: [String: Response], allowsCORS: Bool = false,
         onReady: ((String) -> Void)? = nil) throws {
        self.routes = routes
        self.allowsCORS = allowsCORS
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            Task { @MainActor in
                guard let self, !self.stopped, !self.ready else { return }
                self.ready = true
                onReady?(self.root)
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.stopped, self.connections.count < 16 else {
                    connection.cancel()
                    return
                }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receiveRequest(on: connection, partial: Data())
            }
        }
        listener.start(queue: .main)
    }

    private func receiveRequest(on connection: NWConnection, partial: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - partial.count) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, !self.stopped else { connection.cancel(); return }
                let bytes = partial + (data ?? Data())
                if bytes.range(of: Data([13, 10, 13, 10])) != nil,
                   let end = bytes.range(of: Data([13, 10]))?.lowerBound {
                    let line = String(decoding: bytes.prefix(upTo: end), as: UTF8.self)
                    self.respond(on: connection, to: line)
                } else if complete || error != nil || bytes.count >= 8192 {
                    self.close(connection)
                } else {
                    self.receiveRequest(on: connection, partial: bytes)
                }
            }
        }
    }

    private func respond(on connection: NWConnection, to line: String) {
        let fields = line.split(separator: " ")
        let value = fields.count == 3 && fields[0] == "GET" ? routes[String(fields[1])] : nil
        let status = value == nil ? "404 Not Found" : "200 OK"
        let body = value?.body ?? Data()
        let mime = value?.mime ?? "text/plain"
        let cors = allowsCORS ? "Access-Control-Allow-Origin: *\r\n" : ""
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(body.count)\r\n"
            + "\(cors)Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                connection.cancel()
                self?.connections.removeValue(forKey: ObjectIdentifier(connection))
            }
        })
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    func stop() {
        stopped = true
        listener.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
    }
}
