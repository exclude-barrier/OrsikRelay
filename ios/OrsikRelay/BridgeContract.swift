import CoreFoundation
import Foundation

extension BridgeClient {
    static func pairingLink(_ url: URL) throws -> (address: URL, code: String) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "orsik", parts.host == "pair", parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              let server = items.first(where: { $0.name == "server" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw BridgeError.invalidInput
        }
        let normalized = try pairingCode(code)
        guard code == normalized else { throw BridgeError.invalidInput }
        return (try address(server), normalized)
    }

    static func pairingCode(_ input: String) throws -> String {
        let alphabet = Set("ABCDEFGHJKMNPQRSTVWXYZ123456789".utf8)
        let code = input.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        guard input.utf16.count <= 64, input.unicodeScalars.allSatisfy({ $0.isASCII || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw BridgeError.invalidInput
        }
        guard code.utf8.count == 24, code.utf8.allSatisfy(alphabet.contains)
        else { throw BridgeError.invalidInput }
        return code
    }

    static func credential(_ data: Data, address: URL) throws -> BridgeProfile {
        let result = try object(data)
        let fields: Set<String> = ["object", "device_id", "device_key", "profile", "label", "permissions", "issued_at"]
        guard Set(result.keys) == fields, result["object"] as? String == "hermes.device.credential",
              let identifier = result["device_id"] as? String, let id = UUID(uuidString: identifier),
              let key = result["device_key"] as? String,
              key.utf8.count == 46, key.range(of: #"^hd_[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil,
              result["profile"] is String, result["label"] is String,
              let permissions = result["permissions"] as? [String],
              permissions.sorted() == ["approvals", "chat", "runs"],
              let issued = number(result["issued_at"]), issued.doubleValue.isFinite
        else { throw BridgeError.incompatible }
        return BridgeProfile(address: address, deviceID: id, key: key)
    }

    static func validateCapabilities(_ data: Data) throws -> Bool {
        let root = try object(data)
        guard root["object"] as? String == "hermes.api_server.capabilities",
              root["platform"] as? String == "hermes-agent",
              let auth = root["auth"] as? [String: Any], auth["type"] as? String == "bearer",
              isTrue(auth["required"]), let runtime = root["runtime"] as? [String: Any],
              runtime["mode"] as? String == "server_agent", runtime["tool_execution"] as? String == "server",
              let features = root["features"] as? [String: Any], isTrue(features["session_resources"]),
              isTrue(features["session_chat_streaming"]), isTrue(features["run_approval_response"]),
              let endpoints = root["endpoints"] as? [String: Any],
              let device = features["device_credentials"] as? [String: Any],
              Set(device.keys) == ["enabled", "protocol_version", "pair_endpoint", "self_revoke_endpoint"],
              isTrue(device["enabled"]), integer(device["protocol_version"]) == 1,
              device["pair_endpoint"] as? String == "device_pair",
              device["self_revoke_endpoint"] as? String == "device_self_revoke",
              let approvals = features["session_chat_interactive_approvals"] as? [String: Any],
              Set(approvals.keys) == ["enabled", "protocol_version", "event", "choices", "response_endpoint"],
              isTrue(approvals["enabled"]), integer(approvals["protocol_version"]) == 1,
              approvals["event"] as? String == "approval.request",
              approvals["choices"] as? [String] == ["once", "deny"],
              approvals["response_endpoint"] as? String == "run_approval"
        else { throw BridgeError.incompatible }

        for (name, method, path) in [
            ("health", "GET", "/health"),
            ("sessions", "GET", "/api/sessions"),
            ("session_chat_stream", "POST", "/api/sessions/{session_id}/chat/stream"),
            ("device_pair", "POST", "/v1/devices/pair"),
            ("device_self_revoke", "POST", "/v1/devices/self/revoke"),
            ("run_approval", "POST", "/v1/runs/{run_id}/approval")
        ] {
            guard let endpoint = endpoints[name] as? [String: String],
                  endpoint["method"] == method, endpoint["path"] == path
            else { throw BridgeError.incompatible }
        }
        let resolution = endpoints["run_unknown_resolution"] as? [String: String]
        return isTrue(features["run_unknown_resolution"]) && resolution?["method"] == "POST"
            && resolution?["path"] == "/v1/runs/{run_id}/resolve-unknown"
    }
}

func object(_ data: Data) throws -> [String: Any] {
    guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { throw BridgeError.incompatible }
    return result
}

private func isTrue(_ value: Any?) -> Bool {
    guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
    return value.boolValue
}

func number(_ value: Any?) -> NSNumber? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
    return value
}

func integer(_ value: Any?) -> Int64? {
    guard let value = number(value), !"fd".contains(String(cString: value.objCType)),
          let exact = Int64(value.stringValue) else { return nil }
    return exact
}

struct StreamTurn {
    let sessionID: String
    var runID: String?
    private(set) var sequence: Int64 = 0
    private(set) var messageID: String?
    private(set) var answer = ""
    private(set) var approval: String?
    private(set) var assistantCompleted = false
    private(set) var terminal: RunStatus?

    init(sessionID: String, runID: String? = nil) {
        self.sessionID = sessionID
        self.runID = runID
    }

    mutating func receive(_ event: String, _ text: String) throws -> Bool {
        let payload = try object(Data(text.utf8))
        guard payload["session_id"] as? String == sessionID,
              let id = payload["run_id"] as? String, BridgeClient.validID(id),
              runID == nil || runID == id, sequence < Int64.max,
              let next = integer(payload["seq"]), next == sequence + 1,
              let timestamp = number(payload["ts"]), timestamp.doubleValue.isFinite, timestamp.doubleValue >= 0
        else { throw BridgeError.incompatible }
        if terminal != nil {
            guard event == "done" else { throw BridgeError.incompatible }
            return true
        }
        if sequence == 0 && event != "run.started" && event != "run.failed" && event != "error" {
            throw BridgeError.incompatible
        }
        let inMessage = messageID != nil && !assistantCompleted
        switch event {
        case "run.started":
            guard sequence == 0 else { throw BridgeError.incompatible }
            runID = id
        case "message.started":
            guard messageID == nil, let message = payload["message"] as? [String: Any],
                  let id = message["id"] as? String, BridgeClient.validID(id),
                  message["role"] as? String == "assistant" else { throw BridgeError.incompatible }
            messageID = id
        case "assistant.delta":
            guard inMessage, payload["message_id"] as? String == messageID,
                  let delta = payload["delta"] as? String, delta.utf16.count <= 32 * 1024,
                  answer.utf16.count + delta.utf16.count <= 1_048_576 else { throw BridgeError.incompatible }
            answer += delta
        case "assistant.completed":
            guard inMessage, payload["message_id"] as? String == messageID else { throw BridgeError.incompatible }
            if let content = payload["content"], !(content is NSNull) {
                guard let text = content as? String, text.utf16.count <= 1_048_576
                else { throw BridgeError.incompatible }
                answer = text
            }
            assistantCompleted = true
            approval = nil
        case "approval.request":
            guard inMessage, Set(payload.keys) == [
                "session_id", "run_id", "seq", "ts", "request_id", "description", "choices"
            ], let request = payload["request_id"] as? String,
            id.utf8.count == 36, id.range(of: #"^run_[0-9a-f]{32}$"#, options: .regularExpression) != nil,
            request.utf8.count == 32, request.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
            payload["description"] as? String == "A dangerous action requires your approval.",
            payload["choices"] as? [String] == ["once", "deny"] else { throw BridgeError.incompatible }
            approval = request
        case "tool.started", "tool.completed", "tool.failed", "tool.progress", "assistant.commentary",
             "reasoning.started", "reasoning.delta", "reasoning.completed":
            guard inMessage else { throw BridgeError.incompatible }
            if event == "tool.started" { approval = nil }
        case "run.completed", "run.cancelled":
            guard assistantCompleted else { throw BridgeError.incompatible }
            terminal = event == "run.completed" ? .completed : .cancelled
        case "run.failed", "error":
            terminal = .failed
        default:
            throw BridgeError.incompatible
        }
        if terminal != nil {
            runID = id
            approval = nil
        }
        sequence = next
        return false
    }
}
