"""Loopback-only TLS proxy for simulator tests, with one intentional SSE cut."""

import argparse
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import ssl
import subprocess
import threading
import time
from urllib.parse import urlsplit


class FixtureProxy(ThreadingHTTPServer):
    def __init__(self, bridge_port, cert, key, fixture):
        super().__init__(("127.0.0.1", 0), FixtureHandler)
        self.bridge_port = bridge_port
        self.fixture = fixture
        self.pairing_lock = threading.Lock()
        self.count_lock = threading.Lock()
        self.counts = {"starts": 0, "reattaches": 0, "statusReads": 0, "resolutions": 0}
        self.fail_history_once = False
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(cert, key)
        self.socket = context.wrap_socket(self.socket, server_side=True)


class FixtureHandler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        # The request URL and headers can contain disposable test credentials.
        pass

    def request_body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = bytearray()
            while True:
                size = int(self.rfile.readline(128).split(b";", 1)[0], 16)
                if size == 0:
                    return bytes(body)
                if len(body) + size > 65536:
                    raise ValueError("fixture request exceeds 64 KiB")
                body.extend(self.rfile.read(size))
                if self.rfile.read(2) != b"\r\n":
                    raise ValueError("invalid chunk terminator")
        size = int(self.headers.get("Content-Length", "0"))
        if not 0 <= size <= 65536:
            raise ValueError("fixture request exceeds 64 KiB")
        return self.rfile.read(size)

    def send_body(self, status, content_type, payload):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def proxy(self):
        if self.path == "/mobile/__fixture/pairing-code" and self.command == "POST":
            with self.server.pairing_lock:
                fixture = self.server.fixture
                fixture.stdin.write(b"pairing-code\n")
                fixture.stdin.flush()
                code = fixture.stdout.readline().decode().strip()
            if not code:
                self.send_error(502)
                return
            self.send_body(200, "application/json", json.dumps({"code": code}).encode())
            return
        if self.path == "/mobile/__fixture/counts" and self.command == "GET":
            with self.server.count_lock:
                payload = json.dumps(self.server.counts).encode()
            self.send_body(200, "application/json", payload)
            return
        if not self.path.startswith("/mobile/"):
            self.send_error(404)
            return

        target = self.path.removeprefix("/mobile")
        path = urlsplit(target).path
        is_start = self.command == "POST" and path.endswith("/chat/stream")
        is_resolution = self.command == "POST" and path.endswith("/resolve-unknown")
        with self.server.count_lock:
            fail_history = (self.command == "GET" and path == "/api/sessions/ios-smoke/messages"
                            and self.server.fail_history_once)
            if fail_history:
                self.server.fail_history_once = False
            if is_start:
                self.server.counts["starts"] += 1
            if is_resolution:
                self.server.counts["resolutions"] += 1
            if self.command == "GET" and "/runs/" in path:
                key = "reattaches" if path.endswith("/stream") else "statusReads"
                self.server.counts[key] += 1
                if key == "reattaches":
                    self.server.fail_history_once = True
        if fail_history:
            self.send_body(503, "application/json", b'{"error":{"code":"fixture_history_unavailable"}}')
            return
        upstream = http.client.HTTPConnection("127.0.0.1", self.server.bridge_port, timeout=15)
        try:
            headers = {key: self.headers[key] for key in
                       ("Authorization", "Content-Type", "X-Hermes-Interactive-Approvals")
                       if key in self.headers}
            body = self.request_body() if self.command == "POST" else None
            if is_start and json.loads(body or b"null") != {"message": "Simulator hello"}:
                self.send_body(400, "application/json", b'{"error":{"code":"unexpected_fixture_prompt"}}')
                return
            if is_resolution and json.loads(body or b"null") != {
                "admission_id": "test-admission", "execution_generation": 2
            }:
                self.send_body(400, "application/json", b'{"error":{"code":"unexpected_fixture_resolution"}}')
                return
            upstream.request(self.command, target, body, headers)
            with upstream.getresponse() as response:
                content_type = response.getheader("Content-Type", "application/octet-stream")
                if is_start and response.status == 200 and content_type.startswith("text/event-stream"):
                    # Forward one complete SSE frame, then close only the client side.
                    self.send_response(response.status)
                    self.send_header("Content-Type", content_type)
                    self.end_headers()
                    while line := response.readline(65536):
                        self.wfile.write(line)
                        if line in (b"\r\n", b"\n"):
                            break
                    self.wfile.flush()
                else:
                    self.send_body(response.status, content_type, response.read())
        finally:
            upstream.close()

    do_GET = proxy
    do_POST = proxy


def bridge_metadata(process, path):
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("Rust fixture exited before starting")
        if path.exists():
            try:
                return json.loads(path.read_text())
            except json.JSONDecodeError:
                pass  # The fixture may still be writing the small metadata file.
        time.sleep(0.1)
    raise RuntimeError("Rust fixture did not publish metadata")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture")
    parser.add_argument("work", type=Path)
    parser.add_argument("cert")
    parser.add_argument("key")
    parser.add_argument("test_config", type=Path)
    args = parser.parse_args()
    metadata_path = args.work / "bridge.json"
    with subprocess.Popen([args.fixture, str(metadata_path)], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as fixture:
        try:
            metadata = bridge_metadata(fixture, metadata_path)
            with FixtureProxy(metadata["bridgePort"], args.cert, args.key, fixture) as proxy:
                config = {"address": f"https://localhost:{proxy.server_port}/mobile"}
                temporary = args.test_config.with_suffix(".tmp")
                temporary.write_text(json.dumps(config))
                temporary.replace(args.test_config)
                proxy.serve_forever()
        finally:
            fixture.stdin.close()


if __name__ == "__main__":
    # Turn SIGTERM into an exception so the bridge child's stdin closes.
    import signal

    def stop(*_):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, stop)
    main()
