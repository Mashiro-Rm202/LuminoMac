"""Loopback-only Range/302 fixtures for the actual libmpv stream callbacks."""
import http.server
import io
import json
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
hls_dir = None
if shutil.which("ffmpeg"):
    with tempfile.TemporaryDirectory() as root:
        path = root + "/indexed.mkv"
        sub = root + "/embedded.srt"
        with open(sub, "w") as fh:
            fh.write("1\n00:00:00,000 --> 00:01:20,000\nEmbedded English\n\n")
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                        "testsrc2=size=640x360:rate=24:duration=90", "-i", sub,
                        "-metadata:s:s:0", "language=eng", "-disposition:s:0", "default", "-c:v", "libx264",
                        "-g", "48", "-preset", "ultrafast", "-b:v", "2400k", path],
                       timeout=40, check=True)
        with open(path, "rb") as sample:
            video = sample.read()
    hls_tmp = tempfile.TemporaryDirectory()
    hls_dir = hls_tmp.name
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                    "testsrc2=size=320x180:rate=24:duration=30", "-c:v", "libx264",
                    "-g", "120", "-keyint_min", "120", "-sc_threshold", "0",
                    "-preset", "ultrafast", "-b:v", "800k",
                    "-f", "hls", "-hls_time", "5", "-hls_list_size", "0",
                    "-hls_segment_filename", hls_dir + "/seg%03d.ts",
                    hls_dir + "/index.m3u8"],
                   timeout=40, check=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply_json(self, body):
        content = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def do_POST(self):
        payload = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path.startswith("/Sessions/Playing"):
            event = json.loads(payload)
            requests.append((self.path.partition("?")[0], (event["ItemId"], event.get("PlaySessionId"))))
            self.reply_json('{}')
            return
        match = re.match(r"/Items/e(\d+)/PlaybackInfo", self.path)
        if match and "IsPlayback=false" not in self.path:
            requests.append(("episode", int(match[1])))
        if match and match[1] != "5":
            self.reply_json(json.dumps({"PlaySessionId": "session-" + match[1], "MediaSources": [
                {"Id": "source", "Bitrate": 8000000, "DirectStreamUrl": "/indexed.mkv"}
            ]}))
        elif self.path.startswith("/Items/e5/PlaybackInfo"):
            is_preview = "IsPlayback=false" in self.path
            requests.append(("preview" if is_preview else "switch", 0))
            psid = "preview-session" if is_preview else "formal-session"
            self.reply_json(f'{{"MediaSources":[{{"Id":"source","Bitrate":8000000,"DirectStreamUrl":"/next.mkv?MediaSourceId=source&Static=true&PlaySessionId={psid}"}}]}}')
        else:
            self.reply_json('{}')

    def do_GET(self):
        query = self.path.partition("?")[2]
        self.path = self.path.split("?")[0]
        if self.path == "/Users/u/Items/e4":
            self.reply_json('{"Id":"e4","Name":"four","Type":"Episode","SeriesId":"show","SeasonId":"season","IndexNumber":4}')
            return
        if self.path == "/Shows/show/Episodes":
            assert "MediaSources" not in query
            self.reply_json('{"Items":[{"Id":"e4","Name":"four","Type":"Episode","IndexNumber":4}]}')
            return
        if self.path == "/Users/u/Items" and "ParentId=season" in query:
            requests.append(("season fallback", 0))
            time.sleep(0.26)
            self.reply_json(json.dumps({"Items": [
                dict(Id=f"e{i}", Name=f"Episode {i}", Type="Episode", IndexNumber=i,
                     SeasonId="season", SeriesId="show") for i in range(1, 25)
            ]}))
            return
        if self.path.startswith("/hls/") and hls_dir:
            name = self.path.split("/")[-1]
            full = hls_dir + "/" + name
            try:
                with open(full, "rb") as fh:
                    blob = fh.read()
                self.send_response(200)
                self.send_header("Content-Type", "application/vnd.apple.mpegurl" if name.endswith(".m3u8") else "video/mp2t")
                self.send_header("Content-Length", str(len(blob)))
                self.end_headers()
                self.wfile.write(blob)
            except OSError:
                self.send_error(404)
            return
        if self.path.endswith(".srt"):
            if self.path == "/slow-sub.srt":
                time.sleep(13)
            requests.append((self.path, 0))
            content = b"1\n00:00:00,000 --> 00:00:09,000\nLumino\n\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)
            return
        payload = video if self.path in ("/indexed.mkv", "/next.mkv") else media
        if self.path == "/etag-change.mkv" and "PlaySessionId=e1" in query:
            payload = b"OLD!" + payload[4:]
        match = re.fullmatch(r'bytes=(\d+)-(\d*)', self.headers.get("Range", ""))
        if not match:
            self.send_error(400)
            return
        start, end = int(match[1]), int(match[2]) if match[2] else len(payload) - 1
        if self.path == "/next.mkv" and start == 0:
            requests.append(("preview budget", end + 1))
        if self.path == "/resume-preview.mkv" and start == 0:
            requests.append(("resume preview budget", end + 1))
        if self.path == "/resume-preview.mkv" and start == 1048576:
            requests.append(("resume probe budget", end - start + 1))
        if self.path == "/truncated.mkv":
            payload = video[:540000]
        end = min(end, len(payload)-1)
        requests.append((self.path, start))
        if self.path == "/slow-preview.mkv":
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(payload)}")
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("ETag", '"slow-v1"')
            self.end_headers()
            try:
                head = min(262144, end - start + 1)
                self.wfile.write(payload[start:start+head])
                self.wfile.flush()
                time.sleep(2.5)
                self.wfile.write(payload[start+head:end+1])
            except OSError:
                pass
            return
        if self.path == "/redirect.mkv":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{alternate.server_port}/media.mkv")
            self.end_headers()
            return
        if self.path == "/retry.mkv" and requests.count((self.path, start)) == 1:
            self.send_error(503)
            return
        if self.path == "/idle.mkv" and requests.count((self.path, start)) == 1 and start == 0:
            time.sleep(11)
        if self.path == "/blocked.mkv":
            time.sleep(8)
        if start > 20_000_000:
            time.sleep(0.45)
        self.send_response(200 if self.path == "/ignored.mkv" else 206)
        wrong = self.path == "/wrong.mkv" or (self.path == "/bad-seek.mkv" and start > 20_000_000)
        first = start + 1 if wrong else start
        self.send_header("Content-Range", f"bytes {first}-{end}/{len(payload)}")
        self.send_header("Content-Length", str(end - start + 1))
        if self.path in ("/next.mkv", "/preview.mkv", "/resume-preview.mkv", "/session-next.mkv"):
            self.send_header("ETag", '"etag-v1"')
        if self.path == "/etag-change.mkv":
            self.send_header("ETag", '"etag-v1"' if 'PlaySessionId=e1' in query else '"etag-v2"')
        self.end_headers()
        try:
            self.wfile.write(payload[start:end+1])
        except OSError:
            pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, \
     http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as alternate:
    threading.Thread(target=alternate.serve_forever, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    args = [sys.argv[1], f"http://127.0.0.1:{server.server_port}"]
    if "--window" in sys.argv:
        if not video:
            sys.exit("Window HTTP test requires ffmpeg")
        subprocess.run([args[0], args[1] + "/indexed.mkv"], timeout=90, check=True)
        server.shutdown()
        assert ('/indexed.mkv', 0) in requests
        assert requests.count(("season fallback", 0)) == 1, requests
        assert [i for action, i in requests if action == "episode"] == [4, 3, 4, 6, 4, 5], requests
        assert ("preview budget", 10_000_000) in requests, requests
        assert requests.count(("/next.mkv", 0)) == 1, requests
        assert requests.index(("preview", 0)) < requests.index(("/next.mkv", 0)) < requests.index(("switch", 0))
        for episode in ["3", "4", "6"]:
            pair = ("e" + episode, "session-" + episode)
            assert ("/Sessions/Playing", pair) in requests, requests
            assert ("/Sessions/Playing/Stopped", pair) in requests, requests
        assert ("/Sessions/Playing", ("e5", "formal-session")) in requests, requests
        print("PASS loopback window, episode session start/stop, preview before switch, prefix downloaded once")
        sys.exit(0)
    subprocess.run(args + (["video"] if video else []), timeout=110, check=True)
    server.shutdown()
preview_reads = [offset for path, offset in requests if path == "/preview.mkv"]
assert preview_reads.count(0) == 1 and 5_000_000 in preview_reads, preview_reads
assert sum(1 for offset in preview_reads if offset < 5_000_000) == 1, preview_reads
assert ("/redirect.mkv", 0) in requests, requests
print("PASS two-port 302, prefix fetched once, no duplicate fetch after 13s rewind, seed isolated by URL")
assert any(path == '/media.mkv' and start > 20_000_000 for path, start in requests), requests
assert requests.count(('/retry.mkv', 0)) == 2, requests
assert requests.count(('/idle.mkv', 0)) == 1, requests
assert all((f'/{name}.mkv', 0) in requests for name in ['ignored', 'wrong', 'blocked']), requests
srt_reqs = [p for p, _ in requests if p.endswith('.srt')]
assert srt_reqs[0] == '/2.srt' and '/slow-sub.srt' in srt_reqs and all(p in ('/2.srt', '/slow-sub.srt') for p in srt_reqs), srt_reqs
session_reads = [offset for path, offset in requests if path == "/session-next.mkv"]
assert session_reads.count(0) == 3 and any(o >= 5_000_000 for o in session_reads), session_reads
assert ("resume preview budget", 1048576) in requests, requests
assert ("resume probe budget", 1) in requests, requests
if video:
    assert any(p == '/indexed.mkv' and offset > len(video) * .8 for p, offset in requests), requests
print("PASS HTTP offsets, PlaySessionId reuse, ETag guard, timeout partial seed, resume header cap")
print("PASS HLS and indexed MKV" if video else "SKIP HLS and indexed MKV (ffmpeg unavailable)")
