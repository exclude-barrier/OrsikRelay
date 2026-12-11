import XCTest
@testable import OrsikRelay

final class BridgeRecoveryTests: XCTestCase {
    private struct Fixture: Decodable {
        let address: String
        let code: String
    }

    private struct Counts: Decodable {
        let starts: Int
        let reattaches: Int
        let statusReads: Int
    }

    @MainActor
    func testPairAndResumeTheSameRunOverHTTPS() async throws {
        guard let fixtureURL = Bundle(for: Self.self).url(forResource: "LocalBridgeFixture", withExtension: "json") else {
            throw XCTSkip("The local bridge fixture is only present in the simulator smoke test.")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtureURL))
        var mismatched = try XCTUnwrap(URLComponents(string: fixture.address))
        mismatched.host = "127.0.0.1"
        let mismatchedURL = try XCTUnwrap(mismatched.url)
        do {
            try await BridgeClient(baseURL: mismatchedURL).health()
            XCTFail("The bridge accepted a certificate for another host")
        } catch let error as URLError {
            XCTAssertTrue([.serverCertificateUntrusted, .secureConnectionFailed].contains(error.code))
        }

        try ProfileStore.remove()
        defer { try? ProfileStore.remove() }

        let model = RelayModel()
        model.address = fixture.address
        model.code = fixture.code
        await model.pair()
        let paired = try XCTUnwrap(model.profile, model.notice ?? "Pairing failed")
        XCTAssertEqual(try ProfileStore.load()?.deviceID, paired.deviceID)
        XCTAssertEqual(model.sessions.map(\.id), ["ios-smoke"])

        await model.createSession()
        XCTAssertEqual(model.selected?.id, "ios-smoke", model.notice ?? "")
        model.draft = "Simulator hello"
        await model.send()
        let lease = try XCTUnwrap(try ProfileStore.load()?.run, model.notice ?? "Missing run lease")
        XCTAssertEqual(lease.sessionID, "ios-smoke")
        XCTAssertEqual(lease.runID, "run_" + String(repeating: "a", count: 32))

        // A new model simulates restoring state after the client exits.
        let restored = RelayModel()
        await restored.load()
        XCTAssertEqual(restored.profile?.run?.runID, lease.runID)
        restored.draft = "This must never start another turn"
        await restored.send()
        await restored.reconcile(resume: true)
        XCTAssertNil(restored.profile?.run, restored.notice ?? "")
        XCTAssertNil(try ProfileStore.load()?.run)
        XCTAssertEqual(restored.history.compactMap(\.content), ["Simulator hello", "Hallo, 🌍"])

        let countURL = paired.address.appendingPathComponent("__fixture").appendingPathComponent("counts")
        let (data, _) = try await URLSession.shared.data(from: countURL)
        let counts = try JSONDecoder().decode(Counts.self, from: data)
        XCTAssertEqual(counts.starts, 1)
        XCTAssertEqual(counts.reattaches, 1)
        XCTAssertGreaterThanOrEqual(counts.statusReads, 1)

        await restored.disconnect()
        XCTAssertNil(restored.profile, restored.notice ?? "")
        XCTAssertNil(try ProfileStore.load())
        do {
            try await BridgeClient(baseURL: paired.address, key: paired.key).validateCapabilities()
            XCTFail("The revoked device credential was still accepted")
        } catch BridgeError.rejected(401) {
            // Expected from the production bridge.
        }
    }
}
