import SwiftUI

@main
struct OrsikRelayApp: App {
    @State private var relay = RelayModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RelayView(relay: relay)
                .task { await relay.load() }
                .onOpenURL { relay.preparePairingLink($0) }
                .onChange(of: phase) { _, value in
                    if value == .active { Task { await relay.reconcile() } }
                }
        }
    }
}

private struct RelayView: View {
    @Bindable var relay: RelayModel
    @State private var showDisconnect = false
    @State private var showLocalRelease = false
    @State private var showRunResolution = false
    @State private var resolutionTarget: LostRun?

    var body: some View {
        NavigationStack {
            Form {
                if let profile = relay.profile {
                    Section("Bridge") {
                        Text(profile.address.host ?? "")
                        Button("Disconnect", role: .destructive) { showDisconnect = true }
                            .disabled(profile.run != nil || relay.busy)
                    }
                    sessions
                    if let selected = relay.selected { chat(selected) }
                    if profile.run != nil { runControls }
                } else {
                    Section("Pair with a bridge") {
                        TextField("HTTPS address", text: $relay.address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Pairing code", text: $relay.code)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("Check connection") { Task { await relay.probe() } }
                            .disabled(relay.busy || relay.address.isEmpty)
                        Button("Pair") { Task { await relay.pair() } }
                            .disabled(relay.busy || relay.storageUnavailable || relay.address.isEmpty || relay.code.isEmpty)
                    }
                }
                if relay.busy { ProgressView() }
                if let notice = relay.notice { Text(notice) }
            }
            .navigationTitle("Orsik Relay")
            .confirmationDialog("Disconnect this iPhone?", isPresented: $showDisconnect, titleVisibility: .visible) {
                Button("Revoke device and disconnect", role: .destructive) {
                    Task { await relay.disconnect() }
                }
            }
        }
    }

    private var sessions: some View {
        Section("Sessions") {
            ForEach(relay.sessions) { session in
                Button(session.title ?? session.id) { Task { await relay.select(session) } }
            }
            if relay.canLoadMore {
                Button("Load more") { Task { await relay.moreSessions() } }
            }
            Button("Refresh sessions") { Task { await relay.loadSessions() } }
            Button("New session") { Task { await relay.createSession() } }
        }
        .disabled(relay.profile?.run != nil || relay.busy)
    }

    private func chat(_ session: BridgeSession) -> some View {
        Section(session.title ?? "Chat") {
            ForEach(relay.history) { message in
                VStack(alignment: .leading) {
                    Text(message.role == "user" ? "You" : "Hermes").font(.caption)
                    Text(message.content ?? "").textSelection(.enabled)
                }
            }
            if let message = relay.pendingMessage { Text(message).textSelection(.enabled) }
            if !relay.answer.isEmpty { Text(relay.answer).textSelection(.enabled) }
            if relay.streaming { ProgressView("Run in progress") }
            TextField("Message", text: $relay.draft, axis: .vertical)
                .disabled(relay.profile?.run != nil || relay.busy)
            Button("Send") { Task { await relay.send() } }
                .disabled(relay.profile?.run != nil || relay.busy || relay.draft.isEmpty)
        }
    }

    private var runControls: some View {
        Section("Run") {
            if relay.profile?.run?.runID != nil {
                Button("Check status") { Task { await relay.reconcile() } }
                    .disabled(relay.busy || relay.streaming || relay.acting)
                Button("Reconnect stream") { Task { await relay.reconcile(resume: true) } }
                    .disabled(relay.busy || relay.streaming || relay.acting)
                Button("Stop", role: .destructive) { Task { await relay.stop() } }
                    .disabled(relay.busy || relay.acting)
                TextField("Steer message", text: $relay.steerText)
                Button("Steer") { Task { await relay.steer() } }
                    .disabled(relay.busy || relay.acting || relay.steerText.isEmpty)
                if relay.approval != nil {
                    Text("A dangerous action requires your approval.")
                    Button("Allow once") { Task { await relay.decide(allow: true) } }
                        .disabled(relay.acting)
                    Button("Deny", role: .destructive) { Task { await relay.decide(allow: false) } }
                        .disabled(relay.acting)
                }
            } else {
                Text(relay.streaming ? "Waiting for run ID" : "Run start outcome unknown")
            }
            if let lost = relay.lostRun, !relay.busy, !relay.streaming, !relay.acting {
                Button("Close lost run", role: .destructive) {
                    resolutionTarget = lost
                    showRunResolution = true
                }
                .confirmationDialog("Close the run on Hermes?", isPresented: $showRunResolution,
                                    titleVisibility: .visible, presenting: resolutionTarget) { target in
                    Button("Close as interrupted", role: .destructive) {
                        Task { await relay.resolveLostRun(target) }
                    }
                } message: { _ in
                    Text("Hermes reported that it lost track of this run. Check the conversation history before closing it.")
                }
            }
            if relay.canReleaseRunLocally {
                Button("Release in this app", role: .destructive) { showLocalRelease = true }
                    .confirmationDialog("Release the local lock?", isPresented: $showLocalRelease,
                                        titleVisibility: .visible) {
                        Button("Release locally", role: .destructive) { relay.releaseRunLocally() }
                    } message: {
                        Text("The original run may still be active. Check Hermes before sending the same message again.")
                    }
            }
        }
    }
}
