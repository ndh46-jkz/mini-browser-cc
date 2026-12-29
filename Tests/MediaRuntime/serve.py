#!/usr/bin/env python3
"""Range/CORS fixtures for the opt-in MediaRuntimeTests scheme."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
from urllib.parse import urlsplit

parser = argparse.ArgumentParser()
parser.add_argument("fixtures", type=Path, help="Directory containing flower.mp4 and fixture.m3u8/TS segments")
parser.add_argument("--port", type=int, default=8765)
args = parser.parse_args()
PAGE = b"""<!doctype html><meta name="viewport" content="width=device-width">
<video id="late" preload="none"></video><iframe srcdoc="<video preload=none id=hls></video>"></iframe>
<script>
setTimeout(() => {
    document.getElementById('late').src = ['/flower.', 'mp4?fixture=a%2Fb'].join('');
    const child = document.querySelector('iframe').contentDocument;
    child.getElementById('hls').src = ['/fixture.', 'm3u8?iframe=1'].join('');
}, 550);
</script>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_HEAD(self):
        self.respond(False)

    def do_GET(self):
        self.respond(True)

    def respond(self, send_body):
        path = urlsplit(self.path).path
        if path == "/page":
            data, mime = PAGE, "text/html; charset=utf-8"
        elif path == "/embedded":
            data = f'<iframe src="http://localhost:{args.port}/player-frame"></iframe>'.encode()
            mime = "text/html; charset=utf-8"
        elif path == "/player-frame":
            data, mime = b'<video preload="none" src="/flower.mp4?frame=a%2Fb"></video>', "text/html; charset=utf-8"
        elif path == "/network":
            data = b"<script>setTimeout(() => fetch(['/flower.', 'mp4?fetch=a%2Fb'].join('')).then(r => r.arrayBuffer()), 200)</script>"
            mime = "text/html; charset=utf-8"
        elif path == "/empty.mp4":
            self.send_response(204)
            self.send_header("Content-Type", "video/mp4")
            self.end_headers()
            return
        elif re.fullmatch(r"/(?:flower\.mp4|denied\.mp4|fixture\.m3u8|fixture\d+\.ts)", path):
            name = "flower.mp4" if path == "/denied.mp4" else path[1:]
            try:
                data = (args.fixtures / name).read_bytes()
            except FileNotFoundError:
                self.send_error(404)
                return
            mime = {"mp4": "video/mp4", "m3u8": "application/vnd.apple.mpegurl", "ts": "video/mp2t"}[name.rsplit(".", 1)[1]]
        else:
            self.send_error(404)
            return
        size = len(data)
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        start, end = 0, size - 1
        if match:
            start = int(match[1])
            end = min(int(match[2]), end) if match[2] else end
            if start > end:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.end_headers()
                return
        self.send_response(206 if match else 200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-store")
        if path != "/denied.mp4":
            self.send_header("Access-Control-Allow-Origin", "*")
        if match:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if send_body:
            try:
                self.wfile.write(data[start:end + 1])
            except BrokenPipeError:
                pass


with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
    server.serve_forever()
