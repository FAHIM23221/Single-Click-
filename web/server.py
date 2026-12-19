#!/usr/bin/env python3
"""ওয়ান-ক্লিক এডিটর — web server (Python stdlib only).

Wraps ../edit.sh (the v1 engine). Run: ./start.sh  (PORT env, default 8765)
Optional: APP_PASSWORD env enables HTTP Basic auth (any username).
"""
import base64, json, os, queue, re, secrets, subprocess, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent
ENGINE = ROOT.parent / "edit.sh"
DATA = ROOT / "data"
DATA.mkdir(exist_ok=True)
JOBS_FILE = DATA / "jobs.json"
MAX_BYTES = 500 * 1024 * 1024
VIDEO_EXT = {".mp4", ".mov", ".mkv", ".webm", ".avi", ".m4v", ".3gp"}
AUDIO_EXT = {".mp3", ".m4a", ".wav", ".ogg", ".aac"}
PASSWORD = os.environ.get("APP_PASSWORD", "")

lock = threading.Lock()
jobs = {}          # id -> dict
job_queue = queue.Queue()


def load_jobs():
    if JOBS_FILE.exists():
        try:
            for j in json.loads(JOBS_FILE.read_text("utf-8")):
                if j["status"] in ("queued", "processing"):
                    j["status"] = "failed"
                    j["error"] = "সার্ভার রিস্টার্ট হয়েছে, কাজটা শেষ হয়নি"
                jobs[j["id"]] = j
        except Exception:
            pass


def save_jobs():
    tmp = JOBS_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(list(jobs.values()), ensure_ascii=False, indent=1), "utf-8")
    tmp.replace(JOBS_FILE)


def public(j):
    return {k: j.get(k) for k in
            ("id", "name", "status", "stage", "error", "created", "started",
             "finished", "title", "model", "has_srt")}


STAGE_RULES = [("সাইলেন্স কাট", "silence"), ("Whisper", "transcribe"),
               ("স্ক্রিপ্ট মোড", "transcribe"), ("ASR মোড", "transcribe"),
               ("তৈরি:", "render")]


def worker():
    while True:
        jid = job_queue.get()
        j = jobs.get(jid)
        if not j:
            continue
        d = DATA / jid
        with lock:
            j.update(status="processing", stage="silence", started=time.time())
            save_jobs()
        cmd = [str(ENGINE), str(d / j["input"]), "--out", str(d / "output.mp4"),
               "--model", j["model"]]
        if j.get("title"):
            cmd += ["--title", j["title"]]
        if j.get("watermark"):
            cmd += ["--watermark", j["watermark"]]
        if (d / "script.txt").exists():
            cmd += ["--script", str(d / "script.txt")]
        if j.get("music"):
            cmd += ["--music", str(d / j["music"])]
        if not j.get("zoom", True):
            cmd += ["--no-zoom"]
        log = []
        try:
            p = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, text=True)
            for line in p.stdout:
                log.append(line.rstrip())
                for needle, stage in STAGE_RULES:
                    if needle in line and stage != j["stage"]:
                        with lock:
                            j["stage"] = stage
                            save_jobs()
            rc = p.wait()
        except Exception as e:  # engine missing etc.
            rc, log = 1, log + [str(e)]
        (d / "log.txt").write_text("\n".join(log), "utf-8")
        with lock:
            j["finished"] = time.time()
            if rc == 0 and (d / "output.mp4").exists():
                j.update(status="done", stage="done",
                         has_srt=(d / "output.srt").exists())
            else:
                j.update(status="failed",
                         error="এডিট ব্যর্থ হয়েছে। ভিডিওটা ঠিক আছে কিনা দেখে আবার চেষ্টা করুন।")
            save_jobs()


def parse_multipart(body, content_type):
    m = re.search(r'boundary=(?:"([^"]+)"|([^;]+))', content_type)
    if not m:
        raise ValueError("boundary নেই")
    boundary = (m.group(1) or m.group(2)).strip().encode()
    fields, files = {}, {}
    for part in body.split(b"--" + boundary):
        if part in (b"", b"--", b"--\r\n", b"\r\n"):
            continue
        if part.startswith(b"\r\n"):
            part = part[2:]
        if part.endswith(b"\r\n"):
            part = part[:-2]
        if part.endswith(b"--"):
            part = part[:-2].rstrip(b"\r\n")
        head, sep, data = part.partition(b"\r\n\r\n")
        if not sep:
            continue
        disp = head.decode("utf-8", "replace")
        name_m = re.search(r'name="([^"]+)"', disp)
        if not name_m:
            continue
        name = name_m.group(1)
        file_m = re.search(r'filename="([^"]*)"', disp)
        if file_m and file_m.group(1):
            files[name] = (file_m.group(1), data)
        else:
            fields[name] = data.decode("utf-8", "replace")
    return fields, files


def safe_ext(filename, allowed):
    ext = Path(filename).suffix.lower()
    return ext if ext in allowed else None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def authed(self):
        if not PASSWORD:
            return True
        h = self.headers.get("Authorization", "")
        if h.startswith("Basic "):
            try:
                _, pw = base64.b64decode(h[6:]).decode().split(":", 1)
                return secrets.compare_digest(pw, PASSWORD)
            except Exception:
                return False
        return False

    def send_bytes(self, code, body, ctype="application/json; charset=utf-8", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_json(self, code, obj):
        self.send_bytes(code, json.dumps(obj, ensure_ascii=False).encode())

    def guard(self):
        if self.authed():
            return True
        self.send_bytes(401, b'{"error":"password"}',
                        extra={"WWW-Authenticate": 'Basic realm="editor"'})
        return False

    def do_GET(self):
        if not self.guard():
            return
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            return self.send_bytes(200, (ROOT / "index.html").read_bytes(),
                                   "text/html; charset=utf-8")
        if path == "/api/jobs":
            items = sorted(jobs.values(), key=lambda j: -j["created"])
            return self.send_json(200, [public(j) for j in items])
        m = re.fullmatch(r"/api/jobs/([a-f0-9]+)(?:/(download|srt|preview))?", path)
        if m:
            j = jobs.get(m.group(1))
            if not j:
                return self.send_json(404, {"error": "কাজটা পাওয়া যায়নি"})
            kind = m.group(2)
            if not kind:
                return self.send_json(200, public(j))
            f = DATA / j["id"] / ("output.srt" if kind == "srt" else "output.mp4")
            if j["status"] != "done" or not f.exists():
                return self.send_json(404, {"error": "ফাইল তৈরি হয়নি"})
            return self.serve_file(f, download=(kind != "preview"))
        return self.send_json(404, {"error": "not found"})

    def serve_file(self, f, download=True):
        size = f.stat().st_size
        ctype = "video/mp4" if f.suffix == ".mp4" else "text/plain; charset=utf-8"
        start, end, code = 0, size - 1, 200
        rng = self.headers.get("Range", "")
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", rng.strip())
        if m and (m.group(1) or m.group(2)):
            if m.group(1):
                start = int(m.group(1))
                end = int(m.group(2)) if m.group(2) else size - 1
            else:
                start = max(0, size - int(m.group(2)))
            end = min(end, size - 1)
            if start > end:
                return self.send_bytes(416, b"", ctype,
                                       {"Content-Range": f"bytes */{size}"})
            code = 206
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if code == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        if download:
            self.send_header("Content-Disposition",
                             f'attachment; filename="{f.name}"')
        self.end_headers()
        with open(f, "rb") as fh:
            fh.seek(start)
            remaining = end - start + 1
            while remaining > 0:
                chunk = fh.read(min(256 * 1024, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)

    def do_POST(self):
        if not self.guard():
            return
        if urlparse(self.path).path != "/api/jobs":
            return self.send_json(404, {"error": "not found"})
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0 or length > MAX_BYTES:
            return self.send_json(413, {"error": "ফাইল বেশি বড় (সর্বোচ্চ 500MB)"})
        body = self.rfile.read(length)
        try:
            fields, files = parse_multipart(body, self.headers.get("Content-Type", ""))
        except Exception:
            return self.send_json(400, {"error": "আপলোড পড়া যায়নি"})
        if "video" not in files:
            return self.send_json(400, {"error": "ভিডিও ফাইল দিন"})
        vname, vdata = files["video"]
        vext = safe_ext(vname, VIDEO_EXT)
        if not vext:
            return self.send_json(400, {"error": "এই ফরম্যাট চলবে না — mp4/mov/mkv/webm দিন"})
        jid = secrets.token_hex(8)
        d = DATA / jid
        d.mkdir(parents=True)
        (d / f"input{vext}").write_bytes(vdata)
        music_name = None
        if "music" in files:
            mext = safe_ext(files["music"][0], AUDIO_EXT)
            if mext:
                music_name = f"music{mext}"
                (d / music_name).write_bytes(files["music"][1])
        script = (fields.get("script") or "").strip()
        if script:
            (d / "script.txt").write_text(script, "utf-8")
        j = {"id": jid, "name": Path(vname).name[:120], "status": "queued",
             "stage": "queued", "error": None, "created": time.time(),
             "started": None, "finished": None,
             "title": (fields.get("title") or "").strip()[:200],
             "watermark": (fields.get("watermark") or "").strip()[:100],
             "model": "small" if fields.get("model") == "small" else "medium",
             "zoom": fields.get("zoom", "1") != "0",
             "input": f"input{vext}", "music": music_name, "has_srt": False}
        with lock:
            jobs[jid] = j
            save_jobs()
        job_queue.put(jid)
        return self.send_json(201, public(j))


if __name__ == "__main__":
    load_jobs()
    threading.Thread(target=worker, daemon=True).start()
    port = int(os.environ.get("PORT", "8765"))
    print(f"ওয়ান-ক্লিক এডিটর চলছে: http://0.0.0.0:{port}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
