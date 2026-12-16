# Orsik Relay iOS

The SwiftUI prototype supports one paired bridge. It uses Mobile v1 device
credentials in Keychain and native HTTPS through system routing. Both apps use
the same Kotlin SSE parser, pairing-code rules, and run statuses from `shared`.

Mobile CI runs both platforms on every pull request targeting `main`. The
required check passes when both the Android build and iPhone simulator jobs
succeed. Shared Kotlin tests run on the JVM and on the iPhone simulator. When changing the
Mobile v1 contract, update both app entry points and the relevant tests in the
same pull request.

Keep protocol and validation rules in `shared`. Capability validation is
a candidate to move there next. Keep networking,
credential storage, permissions, and UI in the platform apps.

## Build and test without a phone

On an Apple silicon Mac with Xcode, JDK 17 and XcodeGen, run from the repo root:

```sh
./gradlew :shared:iosSimulatorArm64Test :shared:assembleOrsikSharedDebugXCFramework
(cd ios && xcodegen generate)
open ios/OrsikRelay.xcodeproj
```

Select an iPhone simulator and use Product → Test for the contract tests.
The HTTPS recovery test uses a disposable simulator, the real Rust bridge
and a scripted Hermes upstream. To run it on a Mac with the pinned Rust
toolchain installed:

```sh
(cd bridge-rs && cargo build --locked -p orsik-mobile-bridge)
(cd bridge-rs && cargo build --locked -p orsik-bridge-contract --example ios_fixture)
bash ios/test-support/test-on-simulator.sh
```

The test exercises TLS hostname validation, device pairing and revocation,
Keychain persistence, an interrupted stream, and replay after reopening the
client. It also checks local lock release, the resolution of a lost run and
switching sessions after a history refresh fails. The HTTPS endpoint and
its test CA exist only for the life of the test.

The iOS job in Mobile CI publishes `OrsikRelay-iOS-builds`. Extract
`OrsikRelay-simulator.zip` from the artifact and install the app on an already
booted Apple silicon iPhone simulator with
`xcrun simctl install booted OrsikRelay.app`. The device archive contains an
unsigned app build. For an iPhone or TestFlight, generate the project and
select your Apple development team for signing.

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
send until the user deliberately releases the local lock. Check the original
run in Hermes before sending again, since local release leaves the server
alone. If Hermes reports a known run as lost and advertises resolution, the
app offers a separate confirmation to close that specific run on the server.

This prototype covers manual pairing and pairing links, a session list and recent history,
text streaming, Stop, Steer and one-time approvals. In-app QR scanning, additional
server profiles and TestFlight distribution are later milestones.
