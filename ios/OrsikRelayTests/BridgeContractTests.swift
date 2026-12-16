import XCTest
@testable import OrsikRelay

final class BridgeContractTests: XCTestCase {
    func testAddressAllowsBothVPNHostnamesAndPreservesPortAndPrefix() throws {
        for input in ["https://relay.example.net:8443/bridge", "https://relay.tailnet.ts.net"] {
            XCTAssertEqual(try BridgeClient.address(input).absoluteString, input)
        }
        for input in ["http://relay.example.net", "https://user@relay.example.net",
                      "https://relay.example.net?q=secret", "https://relay.example.net#fragment"] {
            XCTAssertThrowsError(try BridgeClient.address(input))
        }
    }

    func testPairingCodeNormalizationAndInvalidAlphabet() throws {
        XCTAssertEqual(try BridgeClient.pairingCode("abcd-efgh_jkmn pqrstvwxyz12"),
                       "ABCDEFGHJKMNPQRSTVWXYZ12")
        XCTAssertThrowsError(try BridgeClient.pairingCode(String(repeating: "I", count: 24)))
        XCTAssertThrowsError(try BridgeClient.pairingCode(String(repeating: "ß", count: 12)))
    }

    func testPairingLinkRequiresUniqueFieldsAndHTTPS() throws {
        let code = "ABCDEFGHJKMNPQRSTVWXYZ12"
        let base = "orsik://pair?server=https%3A%2F%2Frelay.example.net&code="
        let result = try BridgeClient.pairingLink(XCTUnwrap(URL(string: base + code)))
        XCTAssertEqual(result.address.absoluteString, "https://relay.example.net")
        XCTAssertEqual(result.code, code)
        XCTAssertThrowsError(try BridgeClient.pairingLink(XCTUnwrap(URL(string: base + code + "&code=" + code))))
    }

    func testDeviceScopesMustMatch() throws {
        let address = try BridgeClient.address("https://relay.example.net")
        var value: [String: Any] = [
            "object": "hermes.device.credential", "device_id": UUID().uuidString,
            "device_key": "hd_" + String(repeating: "a", count: 43),
            "profile": "home", "label": "phone", "permissions": ["approvals", "runs", "chat"], "issued_at": 1
        ]
        XCTAssertNoThrow(try BridgeClient.credential(JSONSerialization.data(withJSONObject: value), address: address))
        value["permissions"] = ["approvals", "runs", "chat", "admin"]
        XCTAssertThrowsError(try BridgeClient.credential(JSONSerialization.data(withJSONObject: value), address: address))
    }

    func testTurnRequiresTerminalAndDoneForSameRun() throws {
        var turn = StreamTurn(sessionID: "session")
        XCTAssertFalse(try turn.receive("run.started", frame(1)))
        XCTAssertEqual(turn.runID, "run")
        XCTAssertThrowsError(try turn.receive("done", frame(2)))
        XCTAssertThrowsError(try turn.receive("run.failed", frame(3)))
        XCTAssertFalse(try turn.receive("message.started", frame(2, extra: ["message": ["id": "m", "role": "assistant"]])))
        XCTAssertFalse(try turn.receive("assistant.delta", frame(3, extra: ["message_id": "m", "delta": "Hello"])))
        XCTAssertFalse(try turn.receive("assistant.completed", frame(4, extra: ["message_id": "m"])))
        XCTAssertEqual(turn.answer, "Hello")
        XCTAssertFalse(try turn.receive("run.completed", frame(5)))
        XCTAssertEqual(turn.terminal?.wireValue, "completed")
        XCTAssertThrowsError(try turn.receive("done", frame(6, extra: ["run_id": "other"])))
        XCTAssertTrue(try turn.receive("done", frame(6)))
    }

    func testApprovalRejectsRawToolData() throws {
        let run = "run_" + String(repeating: "a", count: 32)
        let request = String(repeating: "b", count: 32)
        var turn = StreamTurn(sessionID: "session", runID: run)
        _ = try turn.receive("run.started", frame(1, extra: ["run_id": run]))
        _ = try turn.receive("message.started", frame(2, extra: ["run_id": run, "message": ["id": "m", "role": "assistant"]]))
        let approval: [String: Any] = [
            "run_id": run, "request_id": request, "description": "A dangerous action requires your approval.",
            "choices": ["once", "deny"]
        ]
        var invalid = approval
        invalid["command"] = "private"
        XCTAssertThrowsError(try turn.receive("approval.request", frame(3, extra: invalid)))
        _ = try turn.receive("approval.request", frame(3, extra: approval))
        XCTAssertEqual(turn.approval, request)
    }

    private func frame(_ sequence: Int, extra: [String: Any] = [:]) throws -> String {
        let fields: [String: Any] = ["session_id": "session", "run_id": "run", "seq": sequence, "ts": 1]
        return String(decoding: try JSONSerialization.data(withJSONObject: fields.merging(extra) { _, rhs in rhs }), as: UTF8.self)
    }
}
