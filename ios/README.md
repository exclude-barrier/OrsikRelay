# Orsik Relay iOS

The SwiftUI prototype supports one paired bridge. It uses Mobile v1 device
credentials in Keychain, the same Kotlin SSE frame parser as Android, and
native HTTPS through system routing.

## Build and test without a phone

On an Apple silicon Mac with Xcode, JDK 17 and XcodeGen, run from the repo root:

```sh
./gradlew :shared:iosSimulatorArm64Test :shared:assembleOrsikSharedDebugXCFramework
(cd ios && xcodegen generate)
open ios/OrsikRelay.xcodeproj
```

Select an iPhone simulator and use Product → Test. GitHub Actions performs
these steps on the iOS workflow. For a physical device select your development
team for app signing.

## Test both network paths on an iPhone

1. Turn off Wi-Fi. Connect WireGuard and enter the home bridge's private HTTPS
   URL. The hostname must resolve over the tunnel and its certificate must
   be trusted by iOS. Check the connection, pair using a fresh one-time code,
   and open or create a session.
2. Send a prompt. Once the run ID has arrived, briefly disconnect WireGuard
   or lock the phone. Reconnect and use **Check status** or **Reconnect stream**.
   Confirm that the app shows the same run and the bridge received one start POST.
3. Switch from WireGuard to Tailscale. Revoke the first pairing when no run is
   active, then pair using the Tailscale Serve HTTPS URL and repeat the same test.
   Both routes use the same bridge API and the system TLS trust store.

The app persists the run lease before sending a turn. Recovery checks the
existing run through GET; reconnecting replays from sequence zero so the app
can rebuild the answer without persisting chat contents. If the bridge no
longer retains that replay, status and history are the fallback. If the start
may have reached the bridge but the app has no run ID, the app blocks a second
send. The server contract has no session-to-active-run discovery for this case.

This prototype covers manual pairing and pairing links, a session list and recent history,
text streaming, Stop, Steer and one-time approvals. In-app QR scanning, additional
server profiles and TestFlight distribution are later milestones.
