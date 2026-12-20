"""Loopback-only Range/302 fixtures for the actual libmpv stream callbacks."""
import http.server
import io
import re
import shutil
import tempfile
import subprocess
import sys
import threading
import time
import wave

buf = io.BytesIO()
with wave.open(buf, 'wb') as audio:
    audio.setnchannels(2)
    audio.setsampwidth(2)
    audio.setframerate(48000)
    audio.writeframes(bytes(48000 * 4 * 180))
media = buf.getvalue()
requests = []
video = None
if shutil.which("ffmpeg"):
    with tempfile.TemporaryDirectory() as root:
        path = root + "/indexed.mkv"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                        "testsrc2=size=640x360:rate=24:duration=90", "-c:v", "libx264",
                        "-g", "48", "-preset", "ultrafast", "-b:v", "2400k", path],
                       timeout=40, check=True)
        with open(path, "rb") as sample:
            video = sample.read()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.endswith(".srt"):
            requests.append((self.path, 0))
            content = b"1\n00:00:00,000 --> 00:00:09,000\nLumino\n\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)
            return
        payload = video if self.path == "/indexed.mkv" else media
        match = re.fullmatch(r'bytes=(\d+)-(\d*)', self.headers.get("Range", ""))
        if not match:
            self.send_error(400)
            return
        start, end = int(match[1]), int(match[2]) if match[2] else len(payload) - 1
        if self.path == "/truncated.mkv":
            payload = video[:540000]
        end = min(end, len(payload)-1)
        requests.append((self.path, start))
        if self.path == "/redirect.mkv":
            self.send_response(302)
            self.send_header("Location", "/media.mkv")
            self.end_headers()
            return
        if self.path == "/retry.mkv" and requests.count((self.path, start)) == 1:
            self.send_error(503)
            return
        if self.path == "/idle.mkv" and requests.count((self.path, start)) == 1 and start == 0:
            time.sleep(7)
        if self.path == "/blocked.mkv":
            time.sleep(8)
        if start > 20_000_000:
            time.sleep(0.45)
        self.send_response(200 if self.path == "/ignored.mkv" else 206)
        wrong = self.path == "/wrong.mkv" or (self.path == "/bad-seek.mkv" and start > 20_000_000)
        first = start + 1 if wrong else start
        self.send_header("Content-Range", f"bytes {first}-{end}/{len(payload)}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        try:
            self.wfile.write(payload[start:end+1])
        except OSError:
            pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    args = [sys.argv[1], f"http://127.0.0.1:{server.server_port}"]
    if "--window" in sys.argv:
        if not video:
            sys.exit("Window HTTP test requires ffmpeg")
        subprocess.run([args[0], args[1] + "/indexed.mkv"], timeout=90, check=True)
        server.shutdown()
        assert ('/indexed.mkv', 0) in requests
        print("PASS window playback over loopback HTTP")
        sys.exit(0)
    subprocess.run(args + (["video"] if video else []), timeout=60, check=True)
    server.shutdown()
assert any(path == '/media.mkv' and start > 20_000_000 for path, start in requests), requests
assert requests.count(('/retry.mkv', 0)) == 2, requests
assert requests.count(('/idle.mkv', 0)) == 2, requests
assert all((f'/{name}.mkv', 0) in requests for name in ['ignored', 'wrong', 'blocked']), requests
assert [p for p, _ in requests if p.endswith('.srt')] == ['/2.srt'], requests
if video:
    assert any(p == '/indexed.mkv' and offset > len(video) * .8 for p, offset in requests), requests
print("PASS HTTP offsets, retry count and redirect ranges")
