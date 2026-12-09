import Foundation
import Network
import os

/// A receiver's port 23 on the loopback: records each line it gets and answers queries from a script.
final class FakeReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var lines: [String] = []
    private var connections = 0
    private let answers: [String: String]

    init(answers: [String: String] = ["PW?": "PWON", "ZM?": "ZMON"]) throws {
        self.answers = answers
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    }

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { state in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                switch state {
                case .ready where first: continuation.resume()
                case .failed(let error) where first: continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: DispatchQueue(label: "fake-receiver"))
        }
        return Int(listener.port?.rawValue ?? 0)
    }

    func stop() { listener.cancel() }

    var received: [String] { lock.withLock { lines } }
    var connectionCount: Int { lock.withLock { connections } }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections += 1 }
        connection.start(queue: DispatchQueue(label: "fake-receiver-connection"))
        read(connection)
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return }
            if let data {
                let text = String(decoding: data, as: UTF8.self)
                for line in text.split(separator: "\r").map(String.init) where !line.isEmpty {
                    self.lock.withLock { self.lines.append(line) }
                    if let answer = self.answers[line] {
                        connection.send(content: Data((answer + "\r").utf8), completion: .idempotent)
                    }
                }
            }
            if !isComplete { self.read(connection) }
        }
    }
}
