#!/usr/bin/env python3
"""Local HTTP fixture for the macOS model download engine tests.

Serves one synthetic model file with HTTP Range support and per-route speed
throttling so the downloader can be exercised without touching real weights:

  /fast/model.bin     normal speed
  /slow/model.bin     throttled to ~64 KB / 60 ms
  /trickle/model.bin  64 KB every 0.25 s: total time far exceeds the idle timeout, gaps never do
  /stall/model.bin     sends 256 KB then goes silent for 30 s (never closes)
  /bad/model.bin      HTTP 500
  /corrupt/model.bin  200/206 with correct Content-Range but wrong bytes
  /stats              JSON: {route: {"requests": n, "bytes": n}}

Usage: python3 model-download-fixture.py [--size BYTES]
Prints one line: <base URL>
"""
import argparse
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAYLOAD = b""
STATS = {}
LOCK = threading.Lock()


def record(route, size):
    with LOCK:
        item = STATS.setdefault(route, {"requests": 0, "bytes": 0})
        item["requests"] += 1
        item["bytes"] += size


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        parts = self.path.lstrip("/").split("/")
        if self.path == "/stats":
            with LOCK:
                body = json.dumps(STATS).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if len(parts) != 2 or parts[1] != "model.bin":
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        route = parts[0]
        if route == "bad":
            record(route, 0)
            self.send_response(500)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        total = len(PAYLOAD)
        start, end = 0, total - 1
        header = self.headers.get("Range")
        if header and header.startswith("bytes="):
            bounds = header[6:]
            first, _, last = bounds.partition("-")
            start = int(first) if first else 0
            end = int(last) if last else total - 1
        end = min(end, total - 1)
        body = PAYLOAD[start:end + 1]
        if route == "corrupt":
            body = bytes((b ^ 0xFF) for b in body)
        self.send_response(206 if header else 200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        if route == "stall":
            try:
                self.wfile.write(body[:256 * 1024])
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            time.sleep(30)
            record(route, 256 * 1024)
            return
        step = 65_536 if route in ("slow", "trickle") else len(body) or 1
        for offset in range(0, len(body), step):
            chunk = body[offset:offset + step]
            try:
                self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                break
            if route == "slow":
                time.sleep(0.06)
            elif route == "trickle":
                time.sleep(0.25)
        record(route, len(body))


def main():
    global PAYLOAD
    parser = argparse.ArgumentParser()
    parser.add_argument("--size", type=int, default=36 * 1024 * 1024)
    args = parser.parse_args()
    PAYLOAD = bytes((i * 31 + 7) % 251 for i in range(args.size))
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(f"http://127.0.0.1:{server.server_port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
