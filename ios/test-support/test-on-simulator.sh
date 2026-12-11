#!/usr/bin/env bash
# Start a disposable TLS endpoint backed by the real bridge. Trust is
# installed on a fresh test simulator and removed with that simulator.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
work=$(mktemp -d)
config="$root/ios/OrsikRelayTests/LocalBridgeFixture.json"
if [[ -e "$config" ]]; then
    echo "Remove the previous test fixture configuration before running." >&2
    exit 1
fi

cleanup() {
    if [[ -n ${proxy_pid:-} ]]; then
        kill "$proxy_pid" 2>/dev/null || true
        wait "$proxy_pid" 2>/dev/null || true
    fi
    if [[ -n ${device:-} ]]; then
        xcrun simctl shutdown "$device" 2>/dev/null || true
        xcrun simctl delete "$device" 2>/dev/null || true
    fi
    rm -f "$config" "${config%.json}.tmp"
    rm -rf "$work"
}
trap cleanup EXIT

read -r runtime device_type < <(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
def version(runtime):
    return tuple(map(int, runtime.rsplit(".iOS-", 1)[1].split("-")))
for runtime in sorted((r for r in devices if ".iOS-" in r), key=version, reverse=True):
    phone = next((d for d in devices[runtime] if d["name"].startswith("iPhone")), None)
    if phone:
        print(runtime, phone["deviceTypeIdentifier"])
        break
else:
    sys.exit("No iPhone simulator runtime is available")
')
device=$(xcrun simctl create "Orsik Relay HTTPS CI" "$device_type" "$runtime")
xcrun simctl boot "$device"

cat > "$work/ca.cnf" <<'CONF'
[req]
distinguished_name = dn
x509_extensions = ca
prompt = no
[dn]
CN = Orsik Relay Simulator CI Root
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
CONF
cat > "$work/server.cnf" <<'CONF'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = localhost
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost
CONF
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -sha256 -config "$work/ca.cnf" \
    -keyout "$work/ca.key" -out "$work/ca.pem" 2>"$work/openssl.log"
openssl req -new -newkey rsa:2048 -nodes -config "$work/server.cnf" \
    -keyout "$work/server.key" -out "$work/server.csr" 2>>"$work/openssl.log"
openssl x509 -req -in "$work/server.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" \
    -CAcreateserial -days 1 -sha256 -extfile "$work/server.cnf" -extensions server \
    -out "$work/server.pem"
openssl x509 -in "$work/ca.pem" -outform DER -out "$work/ca.cer"

xcrun simctl bootstatus "$device" -b
xcrun simctl keychain "$device" add-root-cert "$work/ca.cer"

export BRIDGE_CMD="$root/bridge-rs/target/debug/orsik-mobile-bridge"
python3 ios/test-support/https_fixture.py \
    "$root/bridge-rs/target/debug/examples/ios_fixture" "$work" \
    "$work/server.pem" "$work/server.key" "$config" &
proxy_pid=$!
for _ in {1..100}; do
    [[ -s "$config" ]] && break
    kill -0 "$proxy_pid"
    sleep 0.2
done
[[ -s "$config" ]]

(cd ios && xcodegen generate)
xcodebuild test -project ios/OrsikRelay.xcodeproj -scheme OrsikRelay \
    -destination "id=$device" -parallel-testing-enabled NO CODE_SIGN_IDENTITY=- "$@"
