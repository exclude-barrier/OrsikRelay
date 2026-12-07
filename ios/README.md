# Orsik Relay iOS

The first SwiftUI screen checks HTTPS reachability and validates the Hermes
`/health` response. Pairing and run recovery are the next milestone. The
Kotlin SSE parser and its tests live in `:shared`.

On a Mac with Xcode and XcodeGen, run `cd ios && xcodegen generate`, open
`OrsikRelay.xcodeproj`, and select your development team for device signing.
Run the shared parser tests with `./gradlew :shared:iosSimulatorArm64Test`
from the repository root on Apple silicon.

## Test on an iPhone

1. Turn off Wi-Fi. Connect WireGuard and enter the home bridge's private HTTPS
   URL. The hostname must resolve over the tunnel and its certificate must
   be trusted by iOS. Tap **Check connection** and expect success.
2. Disconnect WireGuard, with Wi-Fi and Tailscale still off, and repeat the
   check. Expect failure for a bridge reachable only inside the home network.
   Reconnect WireGuard and confirm success again.
3. Switch from WireGuard to Tailscale and repeat the check using the HTTPS URL
   provided by Tailscale Serve for the same bridge.

A successful check confirms HTTPS and the health response. The pairing gate
will also verify Mobile v1 capabilities.
