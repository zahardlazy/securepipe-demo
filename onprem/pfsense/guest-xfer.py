#!/usr/bin/env python3
"""Move one file between the host and the pfSense guest over sp-br-wan (run as root).

  guest-xfer.py pull GUEST_PATH HOST_PATH
  guest-xfer.py push HOST_PATH GUEST_PATH

The guest console must be at a shell prompt. A one-request HTTP server on the
bridge address lives only for the duration of the call.
"""
import http.server, os, subprocess, sys, time
from pathlib import Path

HOST, PORT = "10.66.0.1", 8765
VMCTL = Path(__file__).with_name("vmctl.py")


def main():
    mode, src, dst = sys.argv[1:4]
    done = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_PUT(self):
            if mode != "pull" or self.path != "/f":
                return self.send_error(404)
            data = self.rfile.read(int(self.headers["Content-Length"]))
            fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            os.write(fd, data)
            os.close(fd)
            self.send_response(200)
            self.end_headers()
            done.append(len(data))

        def do_GET(self):
            if mode != "push" or self.path != "/f":
                return self.send_error(404)
            data = Path(src).read_bytes()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            done.append(len(data))

    server = http.server.HTTPServer((HOST, PORT), Handler)
    server.timeout = 1
    url = f"http://{HOST}:{PORT}/f"
    line = f"curl -s -T {src} {url}\n" if mode == "pull" else f"curl -s -o {dst} {url}\n"
    subprocess.run([sys.executable, str(VMCTL), "type", line], check=True)
    deadline = time.time() + 45
    while not done and time.time() < deadline:
        server.handle_request()
    if not done:
        raise SystemExit("no transfer within 45s")
    print(f"{mode}: {done[0]} bytes")


if __name__ == "__main__":
    main()
