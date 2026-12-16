import Foundation
import OrsikShared
import Observation

@MainActor @Observable
final class RelayModel {
    private(set) var profile: BridgeProfile?
    private(set) var sessions: [BridgeSession] = []
    private(set) var selected: BridgeSession?
    private(set) var history: [BridgeMessage] = []
    private(set) var answer = ""
    private(set) var approval: String?
    private(set) var pendingMessage: String?
    private(set) var canLoadMore = false
    private(set) var busy = false
    private(set) var streaming = false
    private(set) var acting = false
    private(set) var storageUnavailable = false
    private(set) var notice: String?
    private(set) var lostRun: LostRun?
    var address = ""
    var code = ""
    var draft = ""
    var steerText = ""
    private var nextOffset = 0
    private var attemptedApprovals: Set<String> = []
    private var mayReleaseUnresolvedRun = false

    var canReleaseRunLocally: Bool {
        guard let run = profile?.run, !busy, !streaming, !acting else { return false }
        return run.runID == nil || mayReleaseUnresolvedRun
    }

    private var client: BridgeClient? {
        profile.map { BridgeClient(baseURL: $0.address, key: $0.key) }
    }

    func load() async {
        do {
            profile = try ProfileStore.load()
            storageUnavailable = false
        } catch {
            storageUnavailable = true
            notice = "Could not read the profile from Keychain."
            return
        }
        if profile != nil {
            await loadSessions()
            await reconcile()
        }
    }

    func preparePairingLink(_ url: URL) {
        guard profile == nil, !busy, !storageUnavailable else { return }
        do {
            let link = try BridgeClient.pairingLink(url)
            address = link.address.absoluteString
            code = link.code
            notice = "Verify the bridge address, then tap Pair."
        } catch {
            notice = "Invalid pairing link."
        }
    }

    func probe() async {
        await operation {
            let client = BridgeClient(baseURL: try BridgeClient.address(address))
            try await client.health()
            notice = "Hermes health check passed."
        }
    }

    func pair() async {
        guard profile == nil, !storageUnavailable else { return }
        await operation {
            let client = BridgeClient(baseURL: try BridgeClient.address(address))
            let pairingCode = code
            code = ""
            let paired = try await client.pair(pairingCode)
            do {
                try save(paired)
            } catch {
                try? await BridgeClient(baseURL: paired.address, key: paired.key).revoke(paired)
                throw error
            }
            try await refreshSessions()
        }
    }

    func disconnect() async {
        guard let profile, let client, profile.run == nil else { return }
        await operation {
            do {
                try await client.revoke(profile)
            } catch BridgeError.rejected(401) {
                // A credential already revoked by the administrator is unusable.
            }
            try ProfileStore.remove()
            self.profile = nil
            sessions = []
            selected = nil
            history = []
            clearComposer()
            nextOffset = 0
            canLoadMore = false
        }
    }

    func loadSessions() async {
        await operation { try await refreshSessions() }
    }

    func moreSessions() async {
        guard let client, canLoadMore else { return }
        await operation {
            let page = try await client.sessions(offset: nextOffset)
            let seen = Set(sessions.map(\.id))
            sessions += page.filter { !seen.contains($0.id) }
            nextOffset += page.count
            canLoadMore = page.count == 30
        }
    }

    func select(_ session: BridgeSession) async {
        guard let client, profile?.run == nil else { return }
        await operation {
            let messages = try await client.history(session.id)
            selected = session
            history = messages
            clearComposer()
        }
    }

    func createSession() async {
        guard let client, profile?.run == nil else { return }
        await operation {
            let session = try await client.createSession()
            selected = session
            history = []
            clearComposer()
            try await refreshSessions()
        }
    }

    func send() async {
        guard !busy, !streaming, !acting, let client, var profile, profile.run == nil, let selected else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 32 * 1024 else { return }
        let lease = RunLease(sessionID: selected.id)
        do {
            profile.run = lease
            try save(profile)
        } catch {
            notice = "Could not save the run state in Keychain."
            return
        }
        draft = ""
        attemptedApprovals = []
        pendingMessage = text
        await follow(client, lease: lease, message: text)
    }

    func reconcile(resume: Bool = false) async {
        guard !busy, !streaming, !acting, let client, let lease = profile?.run else { return }
        guard let id = lease.runID else {
            notice = "The start outcome is unknown. A second send is blocked."
            return
        }
        var shouldResume = false
        await operation {
            lostRun = nil
            mayReleaseUnresolvedRun = false
            let (status, lost) = try await client.status(id)
            if status.isTerminal {
                try await finish(client, lease: lease, status: status)
            } else if status == .unknown {
                if let lost, try await client.validateCapabilities() {
                    lostRun = lost
                    notice = "Hermes lost track of this run. Check the history before closing it."
                } else {
                    mayReleaseUnresolvedRun = true
                    notice = "Hermes could not confirm the run. Check its status on the server before releasing it here."
                }
            } else {
                notice = status.wireValue.replacingOccurrences(of: "_", with: " ")
                shouldResume = resume
            }
        }
        if shouldResume { await follow(client, lease: lease, message: nil) }
    }

    func releaseRunLocally() {
        guard canReleaseRunLocally else { return }
        do {
            let text = pendingMessage
            try clearRun()
            clearComposer()
            draft = text ?? ""
            notice = "The local lock was released. Check Hermes for the original run before sending again."
        } catch {
            notice = display(error)
        }
    }

    func resolveLostRun(_ target: LostRun) async {
        guard let client, let lease = profile?.run, lease.runID == target.id,
              lostRun == target else { return }
        await operation {
            lostRun = nil
            do {
                try await client.resolveUnknown(target)
                try await finish(client, lease: lease, status: .interrupted)
            } catch {
                notice = "Could not confirm the resolution. Check the run status before trying again."
            }
        }
    }

    func decide(allow: Bool) async {
        guard let request = approval, let run = profile?.run?.runID, let client,
              !attemptedApprovals.contains(request), !acting else { return }
        attemptedApprovals.insert(request)
        approval = nil
        await action { try await client.decision(run: run, request: request, allow: allow) }
    }

    func stop() async {
        guard let run = profile?.run?.runID, let client else { return }
        await action { try await client.stop(run) }
    }

    func steer() async {
        guard let run = profile?.run?.runID, let client else { return }
        let text = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 32 * 1024 else { return }
        steerText = ""
        await action { try await client.steer(run, input: text) }
    }

    private func follow(_ client: BridgeClient, lease: RunLease, message: String?) async {
        streaming = true
        defer { streaming = false; approval = nil }
        notice = nil
        answer = ""
        var turn = StreamTurn(sessionID: lease.sessionID, runID: lease.runID)
        do {
            try await client.stream(lease, message: message) { event, data in
                let finished = try turn.receive(event, data)
                if var current = profile, let id = turn.runID, current.run?.runID != id {
                    current.run?.runID = id
                    try save(current)
                }
                answer = turn.answer
                approval = turn.approval.flatMap { attemptedApprovals.contains($0) ? nil : $0 }
                return finished
            }
            if let status = turn.terminal { try await finish(client, lease: lease, status: status) }
        } catch BridgeError.rejected(let status) where message != nil && (300...499).contains(status) {
            do {
                try clearRun()
                draft = message ?? ""
                pendingMessage = nil
                notice = "The bridge rejected the start (HTTP \(status))."
            } catch {
                notice = "Could not clear the run state in Keychain."
            }
        } catch {
            notice = profile?.run?.runID == nil
                ? "The start outcome is unknown. A second send is blocked."
                : "Stream interrupted. Check status or reconnect to the same run."
        }
    }

    private func refreshSessions() async throws {
        guard let client else { return }
        sessions = try await client.sessions()
        nextOffset = sessions.count
        canLoadMore = sessions.count == 30
        if let run = profile?.run, selected?.id != run.sessionID {
            let messages = try await client.history(run.sessionID)
            selected = sessions.first { $0.id == run.sessionID } ?? BridgeSession(id: run.sessionID, title: nil)
            history = messages
            clearComposer()
        }
    }

    private func finish(_ client: BridgeClient, lease: RunLease, status: RunServerStatus) async throws {
        try clearRun()
        notice = status.wireValue
        do {
            let messages = try await client.history(lease.sessionID)
            if selected?.id == lease.sessionID {
                history = messages
                answer = ""
                pendingMessage = nil
            }
        } catch {
            notice = "\(status.wireValue). The history could not be refreshed."
        }
    }

    private func clearRun() throws {
        guard var profile else { return }
        profile.run = nil
        try save(profile)
        approval = nil
        lostRun = nil
        mayReleaseUnresolvedRun = false
    }

    private func clearComposer() {
        draft = ""
        steerText = ""
        pendingMessage = nil
        answer = ""
        attemptedApprovals = []
    }

    private func save(_ updated: BridgeProfile) throws {
        try ProfileStore.save(updated)
        profile = updated
    }

    private func operation(_ work: () async throws -> Void) async {
        guard !busy, !streaming, !acting else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do { try await work() } catch { notice = display(error) }
    }

    private func action(_ work: () async throws -> Void) async {
        guard !busy, !acting else { return }
        acting = true
        defer { acting = false }
        do { try await work() } catch { notice = display(error) }
    }

    private func display(_ error: Error) -> String {
        switch error {
        case BridgeError.invalidInput: return "Check the HTTPS address and pairing code."
        case BridgeError.incompatible: return "The bridge response does not match Mobile v1."
        case BridgeError.storage: return "Could not update Keychain."
        case BridgeError.rejected(let code): return "The bridge returned HTTP \(code)."
        default: return "Connection failed. Check the VPN, hostname and HTTPS certificate."
        }
    }
}
