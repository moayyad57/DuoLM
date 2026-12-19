import DuoCore
import Foundation
import Network
import Observation

/// Serves the loaded model over HTTP in the form OpenAI clients expect.
@MainActor @Observable
final class ModelServer {
    private(set) var isRunning = false
    private(set) var onNetwork = false
    private(set) var port = 8080
    private(set) var requests = 0
    private(set) var started: Date?
    var problem: String?

    @ObservationIgnored private var listener: NWListener?
    private let queue = DispatchQueue(label: "duolm.server")

    var address: String { "http://\(onNetwork ? NetworkAddress.wifi ?? "127.0.0.1" : "127.0.0.1"):\(port)/v1" }

    /// `handler` is asked for each request, so a change of model or key takes effect at once.
    func start(port: Int, onNetwork: Bool, handler: @escaping @MainActor () -> APIHandler) {
        stop()
        guard let raw = UInt16(exactly: port), raw >= 1024, let target = NWEndpoint.Port(rawValue: raw) else {
            problem = L("المنفذ لازم يكون بين 1024 و 65535.", "The port must be between 1024 and 65535."); return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let listener: NWListener
            if onNetwork { listener = try NWListener(using: parameters, on: target) } else {
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: target)
                listener = try NWListener(using: parameters)
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    Task { @MainActor in self?.stop(); self?.problem = error.localizedDescription }
                }
            }
            listener.newConnectionHandler = { [weak self, queue] connection in
                let visit = Visit(connection, queue: queue) { @MainActor [weak self] in
                    self?.requests += 1
                    return handler()
                }
                visit.begin()
            }
            listener.start(queue: queue)
            self.listener = listener
            self.port = port; self.onNetwork = onNetwork
            isRunning = true; started = Date(); requests = 0; problem = nil
        } catch { problem = error.localizedDescription }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        started = nil
    }
}

/// One client connection: reads a request, answers, closes.
private final class Visit: @unchecked Sendable {
    private let connection: NWConnection, queue: DispatchQueue, handler: @Sendable () async -> APIHandler
    private var parser = HTTPRequestParser()
    private var work: Task<Void, Never>?

    init(_ connection: NWConnection, queue: DispatchQueue, handler: @escaping @Sendable () async -> APIHandler) {
        self.connection = connection; self.queue = queue; self.handler = handler
    }

    func begin() {
        connection.stateUpdateHandler = { state in
            switch state { case .failed, .cancelled: self.work?.cancel(); self.connection.stateUpdateHandler = nil; default: break }
        }
        connection.start(queue: queue)
        read()
        queue.asyncAfter(deadline: .now() + 20) { if self.work == nil { self.connection.cancel() } } // a client that never finishes its request
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, complete, error in
            if self.work != nil { // answering already: the only news here is that the client left
                if complete || error != nil { self.work?.cancel(); self.connection.cancel() } else { self.read() }
                return
            }
            if let data {
                switch self.parser.append(data) {
                case .needMore: break
                case .invalid(let code): self.work = Task { await self.finish(.error(code, "Bad request")) }
                case .complete(let request): self.work = Task { await self.answer(request) }
                }
            }
            if complete || error != nil { if self.work == nil { self.connection.cancel() } } else { self.read() }
        }
    }

    private func answer(_ request: HTTPRequest) async {
        switch await handler().handle(request) {
        case .response(let response): await finish(response)
        case .stream(let stream):
            await send(HTTPResponse.head(200, "text/event-stream", length: nil))
            do { for try await part in stream { if Task.isCancelled { break }; await send(part) } } catch {}
            close()
        }
    }

    private func finish(_ response: HTTPResponse) async { await send(response.encoded); close() }

    private func send(_ data: Data) async {
        await withCheckedContinuation { c in connection.send(content: data, completion: .contentProcessed { _ in c.resume() }) }
    }

    private func close() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in self.connection.cancel() })
    }
}
