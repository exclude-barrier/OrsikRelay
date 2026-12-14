import XCTest
@testable import OrsikRelay

final class BridgeRecoveryTests: XCTestCase {
    private struct Fixture: Decodable {
        let address: String
    }

    private struct PairingCode: Decodable {
        let code: String
    }

    private struct Counts: Decodable {
        let starts: Int
        let reattaches: Int
        let statusReads: Int
        let resolutions: Int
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
        let codeURL = try XCTUnwrap(URL(string: fixture.address))
            .appendingPathComponent("__fixture").appendingPathComponent("pairing-code")
        var codeRequest = URLRequest(url: codeURL)
        codeRequest.httpMethod = "POST"
        let (codeData, codeResponse) = try await URLSession.shared.data(for: codeRequest)
        XCTAssertEqual((codeResponse as? HTTPURLResponse)?.statusCode, 200)
        model.code = try JSONDecoder().decode(PairingCode.self, from: codeData).code
        await model.pair()
        let paired = try XCTUnwrap(model.profile, model.notice ?? "Pairing failed")
        XCTAssertEqual(try ProfileStore.load()?.deviceID, paired.deviceID)
        XCTAssertEqual(model.sessions.map(\.id), ["ios-smoke", "ios-other"])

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
        XCTAssertEqual(restored.answer, "Hallo, 🌍", "The fixture failed the terminal history refresh.")
        let other = try XCTUnwrap(restored.sessions.first { $0.id == "ios-other" })
        await restored.select(other)
        XCTAssertEqual(restored.selected?.id, other.id)
        XCTAssertTrue(restored.history.isEmpty)
        XCTAssertTrue(restored.answer.isEmpty)
        XCTAssertNil(restored.pendingMessage)
        XCTAssertTrue(restored.draft.isEmpty)

        // Simulate reopening after the start was saved but the run ID never arrived.
        var unresolved = paired
        unresolved.run = RunLease(sessionID: lease.sessionID)
        try ProfileStore.save(unresolved)
        let withoutID = RelayModel()
        await withoutID.load()
        XCTAssertTrue(withoutID.canReleaseRunLocally)
        withoutID.releaseRunLocally()
        XCTAssertNil(withoutID.profile?.run)
        XCTAssertNil(try ProfileStore.load()?.run)

        // Resolve a known run only after Hermes reports it lost and supplies its acknowledgement key.
        unresolved.run?.runID = "run_" + String(repeating: "b", count: 32)
        try ProfileStore.save(unresolved)
        let lost = RelayModel()
        await lost.load()
        let resolution = try XCTUnwrap(lost.lostRun, lost.notice ?? "")
        XCTAssertFalse(lost.canReleaseRunLocally)
        await lost.resolveLostRun(resolution)
        await lost.resolveLostRun(resolution)
        XCTAssertNil(lost.profile?.run, lost.notice ?? "")
        XCTAssertNil(try ProfileStore.load()?.run)

        let countURL = paired.address.appendingPathComponent("__fixture").appendingPathComponent("counts")
        let (data, _) = try await URLSession.shared.data(from: countURL)
        let counts = try JSONDecoder().decode(Counts.self, from: data)
        XCTAssertEqual(counts.starts, 1)
        XCTAssertEqual(counts.reattaches, 1)
        XCTAssertGreaterThanOrEqual(counts.statusReads, 1)
        XCTAssertEqual(counts.resolutions, 1)

        await lost.disconnect()
        XCTAssertNil(lost.profile, lost.notice ?? "")
        XCTAssertNil(try ProfileStore.load())
        do {
            try await BridgeClient(baseURL: paired.address, key: paired.key).validateCapabilities()
            XCTFail("The revoked device credential was still accepted")
        } catch BridgeError.rejected(401) {
            // Expected from the production bridge.
        }
    }
}
