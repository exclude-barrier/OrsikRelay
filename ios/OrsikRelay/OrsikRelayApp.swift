import SwiftUI

@main
struct OrsikRelayApp: App {
    var body: some Scene {
        WindowGroup {
            BridgeProbeView()
        }
    }
}

private struct BridgeProbeView: View {
    @State private var address = ""
    @State private var checking = false
    @State private var result: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            Form {
                Section("Bridge") {
                    TextField("HTTPS address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(checking)

                    Button("Check connection") {
                        checking = true
                        result = nil
                        Task {
                            defer { checking = false }
                            do {
                                try await BridgeProbe.check(address)
                                result = "Hermes health check passed"
                            } catch ProbeError.invalidAddress {
                                result = "Enter a valid HTTPS address."
                            } catch ProbeError.unexpectedResponse {
                                result = "The endpoint did not return the expected Hermes health response."
                            } catch {
                                result = "Connection failed. Check the VPN, hostname and HTTPS certificate."
                            }
                        }
                    }
                    .disabled(checking || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if checking {
                    ProgressView("Checking connection")
                }
                if let result {
                    Text(result)
                }
            }
            .navigationTitle("Orsik Relay")
        }
    }
}
