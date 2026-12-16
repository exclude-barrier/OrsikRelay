import Foundation
import OrsikShared

enum BridgeError: Error {
    case invalidInput
    case incompatible
    case rejected(Int)
    case interrupted
    case storage
}

struct BridgeSession: Decodable, Identifiable {
    let id: String
    let title: String?
}

struct BridgeMessage: Decodable, Identifiable {
    let id: Int
    let role: String
    let content: String?

    private struct Part: Decodable {
        let type: String
        let text: String?
    }

    private enum CodingKeys: String, CodingKey { case id, role, content }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        role = try values.decode(String.self, forKey: .role)
        if let text = try? values.decode(String.self, forKey: .content) {
            content = text
        } else {
            content = (try? values.decode([Part].self, forKey: .content))?
                .filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
        }
    }
}

struct BridgeProfile: Codable {
    let address: URL
    let deviceID: UUID
    let key: String
    var run: RunLease?
}

struct RunLease: Codable {
    let sessionID: String
    var runID: String?
}

struct LostRun: Equatable {
    let id: String
    let admissionID: String
    let generation: Int64
}

enum RunStatus: String, Decodable {
    case queued, running, waiting_for_approval, stopping, unknown
    case completed, failed, cancelled, interrupted

    var terminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .interrupted: return true
        default: return false
        }
    }
}

struct BridgeClient {
    let baseURL: URL
    var key: String? = nil

    static func address(_ input: String) throws -> URL {
        guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else { throw BridgeError.invalidInput }
        return url
    }

    static func validID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.utf16.count <= 256 && value != "." && value != ".." &&
            value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private func request(
        _ path: [String], method: String = "GET", body: [String: Any]? = nil,
        query: [URLQueryItem] = [], accept: String = "application/json"
    ) throws -> URLRequest {
        // Encode IDs as individual path components, including embedded slashes.
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw BridgeError.invalidInput
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let segments = try path.map { segment in
            guard Self.validID(segment),
                  let encoded = segment.addingPercentEncoding(withAllowedCharacters: allowed)
            else { throw BridgeError.invalidInput }
            return encoded
        }
        let prefix = parts.percentEncodedPath
        parts.percentEncodedPath = prefix + (prefix.hasSuffix("/") ? "" : "/") + segments.joined(separator: "/")
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw BridgeError.invalidInput }
        var result = URLRequest(url: url)
        result.httpMethod = method
        result.setValue(accept, forHTTPHeaderField: "Accept")
        if let key { result.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            let data = try JSONSerialization.data(withJSONObject: body)
            result.httpBodyStream = InputStream(data: data)
            result.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
            result.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return result
    }

    private func json(
        _ path: [String], method: String = "GET", body: [String: Any]? = nil,
        query: [URLQueryItem] = [], status: Int = 200
    ) async throws -> Data {
        let session = makeSession(timeout: 20)
        defer { session.invalidateAndCancel() }
        let request = try request(path, method: method, body: body, query: query)
        let (bytes, response) = try await session.bytes(for: request, delegate: BridgeTaskDelegate())
        try validate(response, status: status, mediaType: "application/json")
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2 * 1024 * 1024 else { throw BridgeError.incompatible }
            data.append(byte)
        }
        return data
    }

    func health() async throws {
        struct Health: Decodable { let status: String; let platform: String; let version: String }
        let health = try decode(Health.self, from: await json(["health"]))
        guard health.status == "ok", health.platform == "hermes-agent",
              !health.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw BridgeError.incompatible }
    }

    func pair(_ input: String) async throws -> BridgeProfile {
        let code = try Self.pairingCode(input)
        try await health()
        let data = try await json(["v1", "devices", "pair"], method: "POST", body: ["code": code], status: 201)
        let profile = try Self.credential(data, address: baseURL)
        let authenticated = BridgeClient(baseURL: baseURL, key: profile.key)
        do {
            try await authenticated.validateCapabilities()
            return profile
        } catch {
            try? await authenticated.revoke(profile)
            throw error
        }
    }

    @discardableResult
    func validateCapabilities() async throws -> Bool {
        let data = try await json(["v1", "capabilities"])
        return try Self.validateCapabilities(data)
    }

    func sessions(offset: Int = 0) async throws -> [BridgeSession] {
        let data = try await json(["api", "sessions"], query: [
            URLQueryItem(name: "limit", value: "30"), URLQueryItem(name: "offset", value: String(offset))
        ])
        struct Page: Decodable { let object: String; let data: [BridgeSession] }
        let page = try decode(Page.self, from: data)
        guard page.object == "list", page.data.allSatisfy({ Self.validID($0.id) }),
              Set(page.data.map(\.id)).count == page.data.count else { throw BridgeError.incompatible }
        return page.data
    }

    func createSession() async throws -> BridgeSession {
        let data = try await json(["api", "sessions"], method: "POST", body: ["title": "Orsik Relay"], status: 201)
        struct Created: Decodable { let object: String; let session: BridgeSession }
        let result = try decode(Created.self, from: data)
        guard result.object == "hermes.session", Self.validID(result.session.id)
        else { throw BridgeError.incompatible }
        return result.session
    }

    func history(_ sessionID: String) async throws -> [BridgeMessage] {
        struct Page: Decodable { let object: String; let session_id: String; let data: [BridgeMessage] }
        let data = try await json(["api", "sessions", sessionID, "messages"], query: [
            URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "order", value: "latest")
        ])
        let result = try decode(Page.self, from: data)
        guard result.object == "list", result.session_id == sessionID else { throw BridgeError.incompatible }
        return result.data.reversed().filter { ($0.role == "assistant" || $0.role == "user") && $0.content != nil }
    }

    func status(_ runID: String) async throws -> (state: RunStatus, lost: LostRun?) {
        let run = try object(await json(["v1", "runs", runID]))
        guard run["object"] as? String == "hermes.run", run["run_id"] as? String == runID,
              let name = run["status"] as? String, let state = RunStatus(rawValue: name)
        else { throw BridgeError.incompatible }
        guard state == .unknown, let admissionID = run["admission_id"] as? String,
              Self.validID(admissionID),
              let generation = integer(run["execution_generation"]),
              generation >= 0, generation <= Int32.max
        else { return (state, nil) }
        return (state, LostRun(id: runID, admissionID: admissionID, generation: generation))
    }

    func resolveUnknown(_ run: LostRun) async throws {
        let result = try object(await json(
            ["v1", "runs", run.id, "resolve-unknown"], method: "POST",
            body: ["admission_id": run.admissionID, "execution_generation": run.generation]
        ))
        guard result["run_id"] as? String == run.id else { throw BridgeError.incompatible }
    }

    func stream(
        _ lease: RunLease, message: String?, receive: @MainActor (String, String) throws -> Bool
    ) async throws {
        let root = ["api", "sessions", lease.sessionID]
        var outbound: URLRequest
        if let message {
            outbound = try request(root + ["chat", "stream"], method: "POST",
                                   body: ["message": message], accept: "text/event-stream")
            outbound.setValue("1", forHTTPHeaderField: "X-Hermes-Interactive-Approvals")
        } else if let id = lease.runID {
            outbound = try request(root + ["runs", id, "stream"], query: [
                URLQueryItem(name: "after_seq", value: "0")
            ], accept: "text/event-stream")
        } else {
            throw BridgeError.invalidInput
        }
        let session = makeSession(timeout: 60 * 60)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: outbound, delegate: BridgeTaskDelegate())
        try validate(response, status: 200, mediaType: "text/event-stream")
        let parser = SseFrameParser(maxLineBytes: 1_048_576, maxFrameBytes: 1_048_576, terminalEventName: "done")
        var line = Data()
        var count = 0
        for try await byte in bytes {
            count += 1
            guard count <= 64 * 1024 * 1024, line.count <= 1_048_576
            else { throw BridgeError.incompatible }
            line.append(byte)
            if byte == 10 || byte == 13 {
                guard let chunk = String(data: line, encoding: .utf8) else { throw BridgeError.incompatible }
                line.removeAll(keepingCapacity: true)
                for frame in try parser.feed(chunk: chunk) {
                    guard let event = frame.eventName, let data = frame.data else { throw BridgeError.incompatible }
                    if try await receive(event, data) { return }
                }
            }
        }
        throw BridgeError.interrupted
    }

    func decision(run: String, request: String, allow: Bool) async throws {
        let choice = allow ? "once" : "deny"
        let data = try await json(["v1", "runs", run, "approval"], method: "POST",
                                  body: ["request_id": request, "choice": choice])
        struct Result: Decodable { let object: String; let run_id: String; let choice: String; let resolved: Int }
        let result = try decode(Result.self, from: data)
        guard result.object == "hermes.run.approval_response", result.run_id == run,
              result.choice == choice, result.resolved >= 1 else { throw BridgeError.incompatible }
    }

    func stop(_ run: String) async throws {
        struct Result: Decodable { let run_id: String; let status: RunStatus }
        let result = try decode(Result.self, from: await json(["v1", "runs", run, "stop"], method: "POST", body: [:]))
        guard result.run_id == run, result.status == .stopping || result.status.terminal
        else { throw BridgeError.incompatible }
    }

    func steer(_ run: String, input: String) async throws {
        struct Result: Decodable { let object: String; let run_id: String; let accepted: Bool }
        let result = try decode(Result.self, from: await json(
            ["v1", "runs", run, "steer"], method: "POST", body: ["input": input]
        ))
        guard result.object == "hermes.run.steer", result.run_id == run, result.accepted
        else { throw BridgeError.incompatible }
    }

    func revoke(_ profile: BridgeProfile) async throws {
        struct Result: Decodable { let revoked: Bool; let device_id: UUID }
        let result = try decode(Result.self, from: await json(["v1", "devices", "self", "revoke"], method: "POST"))
        guard result.device_id == profile.deviceID else { throw BridgeError.incompatible }
    }

    private func validate(_ response: URLResponse, status: Int, mediaType: String) throws {
        guard let http = response as? HTTPURLResponse else { throw BridgeError.incompatible }
        guard http.statusCode == status else { throw BridgeError.rejected(http.statusCode) }
        guard http.mimeType?.lowercased() == mediaType else { throw BridgeError.incompatible }
    }

    private func makeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }
}

func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    guard let result = try? JSONDecoder().decode(type, from: data) else { throw BridgeError.incompatible }
    return result
}

private final class BridgeTaskDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        completionHandler(nil)
    }
}
