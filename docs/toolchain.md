# Android Toolchain

## Required Tools

Run Android builds with `./gradlew`. The
[wrapper configuration](../gradle/wrapper/gradle-wrapper.properties) pins Gradle,
and the [version catalog](../gradle/libs.versions.toml) pins the build plugins.

- JDK `17` (e.g. Temurin), in the `PATH` or via `JAVA_HOME`
- Android SDK (default location `~/Android/Sdk`, otherwise set `ANDROID_HOME`) with
  - Android platform `37.1` (`platforms;android-37.1`; target platform remains `targetSdk 36`)
  - Build Tools `36.1.0`
  - Platform Tools
- for instrumentation tests only: Android emulator, an API 36 system image
  (e.g. Google APIs) and an AVD, or a connected device; on Linux
  KVM should be available
- the project-specific SDK path is in `local.properties` (intentionally not
  versioned; Android Studio creates the file, alternatively `sdk.dir=…`)

## Check

```bash
scripts/verify-environment.sh
```

The script respects existing `JAVA_HOME`/`ANDROID_HOME` values, checks Java 17,
the SDK packages and the Gradle wrapper, and reports emulator components only as a
note. Output per check `OK`/`WARN`/`FAIL`, at the end `ENVIRONMENT-OK`
(exit 0) or `ENVIRONMENT-FAIL (<n>)` (exit 1).

## JVM coverage

```bash
./gradlew :app:createDebugUnitTestCoverageReport
python3 scripts/check-risk-coverage.py app/build/reports/coverage/test/debug/report.xml
```

Android CI uploads the JaCoCo report and checks three packages whose code
handles run ownership, network validation or message state. The floors leave
room for small variation from the measured baseline.

| Package | Baseline line / branch | Minimum line / branch |
| --- | --- | --- |
| `domain.run` | 92.08% / 85.56% | 88% / 80% |
| `network` | 91.97% / 87.26% | 85% / 80% |
| `data.message` | 95.68% / 87.04% | 90% / 82% |

The baseline comes from the
[Android CI report for PR #156](https://github.com/exclude-barrier/OrsikRelay/actions/runs/48766779430).
Instrumentation coverage is outside these JVM floors.

## Release minification evaluation

Build a minified release with
`./gradlew -Porsik.minifyRelease=true :app:bundleRelease :app:assembleRelease`.
The release job reports the APK and AAB size difference, checks the R8 mapping
output and verifies the APK signature. Published CI artifacts use the
standard release configuration. Enabling minification for distribution
requires a device smoke test of pairing, session streaming and recovery.

## Bridge (Rust)

The bridge is the Rust workspace `bridge-rs/` (toolchain pinned in
`bridge-rs/rust-toolchain.toml`, dependencies in `bridge-rs/Cargo.lock`).
Every build uses `--locked`.

```bash
cd bridge-rs
cargo fmt --all --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked -p orsik-mobile-bridge          # unit tests
cargo build --locked -p orsik-mobile-bridge
cargo test --locked -p orsik-bridge-contract        # black-box contract suite
bash tests/install-scripts.sh target/debug/orsik-mobile-bridge
```

The required [Bridge CI job](../.github/workflows/bridge.yml) runs these checks
on pull requests to `main`, using the locked release binary for the installer
and contract tests. The [ingress workflow](../.github/workflows/bridge-ingress.yml)
validates the Caddy and Nginx Proxy Manager examples.

`cargo audit` runs nightly (`.github/workflows/bridge-audit.yml`).
