#!/usr/bin/env python3
"""One-click talking-head editor v1.
Input video -> silence cut -> Bengali word captions (karaoke) -> punch-in zoom
-> title/watermark -> loudness-normalized audio (+ optional ducked music)
-> 1080x1920 H.264 MP4 + .srt sidecar.
"""
import argparse, json, os, re, subprocess, sys, tempfile, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
REMOTION = os.path.expanduser("~/workspace/projects/remotion-test")
# Env overrides for server/Docker deployment (see web/Dockerfile).
WHISPER_PY = os.environ.get(
    "OCE_WHISPER_PY", os.path.join(REMOTION, ".venv-whisper/bin/python"))
AUTO_EDITOR = os.environ.get(
    "OCE_AUTO_EDITOR",
    os.path.join(REMOTION, ".venv-tools/bin/auto-editor")
    if os.path.exists(os.path.join(REMOTION, ".venv-tools/bin/auto-editor"))
    else (shutil.which("auto-editor") or ""))
FONT_DIR = os.environ.get("OCE_FONT_DIR",
                          os.path.expanduser("~/.local/share/fonts"))
# Whisper model cache dir (persistent volume on server; empty = HF default).
WHISPER_CACHE = os.environ.get("OCE_WHISPER_CACHE", "")
W, H = 1080, 1920

def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd[:6]), "..." if len(cmd) > 6 else "", flush=True)
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode != 0:
        sys.stderr.write(r.stderr[-3000:])
        raise SystemExit(f"FAILED: {cmd[0]} exit {r.returncode}")
    return r

def probe(path):
    r = run(["ffprobe", "-v", "quiet", "-print_format", "json",
             "-show_format", "-show_streams", path])
    return json.loads(r.stdout)

def duration(path):
    return float(probe(path)["format"]["duration"])

# ---------- 1. silence cut ----------
def silence_cut_ffmpeg(src, dst, tmp):
    """silencedetect -> keep speech segments (padded) -> trim+concat."""
    dur = duration(src)
    r = subprocess.run(["ffmpeg", "-i", src, "-af",
                        "silencedetect=noise=-38dB:d=0.35", "-f", "null", "-"],
                       capture_output=True, text=True)
    sil, start = [], None
    for line in r.stderr.splitlines():
        m = re.search(r"silence_start: ([\d.]+)", line)
        if m: start = float(m.group(1))
        m = re.search(r"silence_end: ([\d.]+)", line)
        if m and start is not None:
            sil.append((start, float(m.group(1)))); start = None
    if start is not None: sil.append((start, dur))
    keep, cur = [], 0.0
    for s, e in sil:
        if s > cur: keep.append((cur, s))
        cur = max(cur, e)
    if cur < dur: keep.append((cur, dur))
    pad = 0.12
    keep = [(max(0, s - pad), min(dur, e + pad)) for s, e in keep if e - s > 0.08]
    merged = []
    for s, e in keep:
        if merged and s - merged[-1][1] < 0.35: merged[-1] = (merged[-1][0], e)
        else: merged.append((s, e))
    if not merged: raise SystemExit("কোনো কথা পাওয়া যায়নি (no speech found)")
    parts = []
    for i, (s, e) in enumerate(merged):
        parts.append(f"[0:v]trim={s:.3f}:{e:.3f},setpts=PTS-STARTPTS[v{i}];"
                     f"[0:a]atrim={s:.3f}:{e:.3f},asetpts=PTS-STARTPTS[a{i}]")
    concat_in = "".join(f"[v{i}][a{i}]" for i in range(len(merged)))
    fc = ";".join(parts) + f";{concat_in}concat=n={len(merged)}:v=1:a=1[v][a]"
    run(["ffmpeg", "-y", "-i", src, "-filter_complex", fc, "-map", "[v]", "-map", "[a]",
         "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
         "-c:a", "aac", "-b:a", "192k", dst])
    return merged

def silence_cut(src, dst, tmp):
    if os.path.exists(AUTO_EDITOR):
        try:
            run([AUTO_EDITOR, src, "--margin", "0.15s", "--smooth", "0.3s,0.1s",
                 "-o", dst, "--no-open"])
            if os.path.exists(dst) and duration(dst) > 0.5:
                return "auto-editor"
        except SystemExit:
            print("auto-editor ব্যর্থ, ffmpeg পদ্ধতিতে যাচ্ছি", flush=True)
    silence_cut_ffmpeg(src, dst, tmp)
    return "ffmpeg-silencedetect"

# ---------- 2. transcribe ----------
TRANSCRIBE_SNIPPET = r"""
import json, os, sys
from faster_whisper import WhisperModel
cache = os.environ.get("OCE_WHISPER_CACHE") or None
model = WhisperModel(sys.argv[2], device="cpu", compute_type="int8",
                     download_root=cache)
segments, info = model.transcribe(sys.argv[1], language="bn",
                                  word_timestamps=True, vad_filter=False,
                                  beam_size=5)
out = []
for seg in segments:
    words = [{"w": w.word.strip(), "s": w.start, "e": w.end}
             for w in (seg.words or []) if w.word.strip()]
    out.append({"s": seg.start, "e": seg.end, "text": seg.text.strip(), "words": words})
json.dump(out, open(sys.argv[3], "w"), ensure_ascii=False)
"""

def transcribe(video, tmp, model="medium"):
    wav = os.path.join(tmp, "audio.wav")
    run(["ffmpeg", "-y", "-i", video, "-vn", "-ac", "1", "-ar", "16000", wav])
    out = os.path.join(tmp, "words.json")
    py = WHISPER_PY if os.path.exists(WHISPER_PY) else sys.executable
    print(f"Whisper ({model}) দিয়ে বাংলা শুনছি...", flush=True)
    run([py, "-c", TRANSCRIBE_SNIPPET, wav, model, out])
    return json.load(open(out))

def speech_span(video, dur):
    """First/last non-silent moment, via silencedetect."""
    r = subprocess.run(["ffmpeg", "-i", video, "-af",
                        "silencedetect=noise=-38dB:d=0.3", "-f", "null", "-"],
                       capture_output=True, text=True)
    sil, start = [], None
    for line in r.stderr.splitlines():
        m = re.search(r"silence_start: ([\d.]+)", line)
        if m: start = float(m.group(1))
        m = re.search(r"silence_end: ([\d.]+)", line)
        if m and start is not None:
            sil.append((start, float(m.group(1)))); start = None
    if start is not None: sil.append((start, dur))
    first = sil[0][1] if sil and sil[0][0] < 0.05 else 0.0
    last = sil[-1][0] if sil and sil[-1][1] > dur - 0.05 else dur
    return first, last

def rescale_timing(segments, video, dur):
    """Whisper word timestamps sometimes compress vs real speech span;
    stretch them onto the actual first/last speech moments if off >15%."""
    words = [w for seg in segments for w in seg["words"]]
    if not words:
        return segments
    a0, a1 = words[0]["s"], words[-1]["e"]
    s0, s1 = speech_span(video, dur)
    if a1 - a0 <= 0 or s1 - s0 <= 0:
        return segments
    ratio = (s1 - s0) / (a1 - a0)
    if 0.85 < ratio < 1.18:
        return segments
    print(f"টাইমিং ঠিক করা হলো: Whisper {a0:.1f}-{a1:.1f}s -> আসল কথা {s0:.1f}-{s1:.1f}s",
          flush=True)
    for seg in segments:
        seg["s"] = s0 + (seg["s"] - a0) * ratio
        seg["e"] = s0 + (seg["e"] - a0) * ratio
        for w in seg["words"]:
            w["s"] = s0 + (w["s"] - a0) * ratio
            w["e"] = s0 + (w["e"] - a0) * ratio
    return segments

def align_script(segments, script_text):
    """Script = ground truth. Distribute script words over ASR timing,
    weighted by word length, respecting segment boundaries proportionally."""
    script_words = [w for w in re.split(r"\s+", script_text.strip()) if w]
    asr_words = [w for seg in segments for w in seg["words"]]
    if not asr_words or not script_words:
        return segments
    t0, t1 = asr_words[0]["s"], asr_words[-1]["e"]
    weights = [max(2, len(w)) for w in script_words]
    total = sum(weights)
    # speech-density map: cumulative ASR word time -> real time, so pauses
    # inside speech don't stretch words unnaturally
    words, acc = [], 0
    for w, wt in zip(script_words, weights):
        s = t0 + (t1 - t0) * acc / total
        acc += wt
        e = t0 + (t1 - t0) * acc / total
        words.append({"w": w, "s": s, "e": e})
    # sentence split on Bengali/English punctuation
    segs, cur = [], []
    for w in words:
        cur.append(w)
        if re.search(r"[।.!?]$", w["w"]):
            segs.append(cur); cur = []
    if cur: segs.append(cur)
    return [{"s": s[0]["s"], "e": s[-1]["e"],
             "text": " ".join(w["w"] for w in s), "words": s} for s in segs]

# ---------- 3. captions (ASS) ----------
def ass_time(t):
    h = int(t // 3600); m = int(t % 3600 // 60); s = t % 60
    return f"{h}:{m:02d}:{s:05.2f}"

def chunk_words(words, max_words=4, max_dur=1.6):
    chunks, cur = [], []
    for w in words:
        if cur and (len(cur) >= max_words or w["e"] - cur[0]["s"] > max_dur
                    or w["s"] - cur[-1]["e"] > 0.6):
            chunks.append(cur); cur = []
        cur.append(w)
    if cur: chunks.append(cur)
    return chunks

def build_ass(segments, title, watermark, dur):
    head = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {W}
PlayResY: {H}
WrapStyle: 2

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Caption,Hind Siliguri,74,&H00FFFFFF,&H0000D7FF,&H00000000,&H96000000,-1,0,0,0,100,100,0,0,1,4,2,2,60,60,400,1
Style: Title,Hind Siliguri,78,&H00FFFFFF,&H0000D7FF,&H00000000,&HC0000000,-1,0,0,0,100,100,0,0,3,14,0,8,70,70,150,1
Style: Watermark,Hind Siliguri,34,&H70FFFFFF,&H70FFFFFF,&H70000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,3,40,40,60,1
Style: Popup,Hind Siliguri,110,&H0000D7FF,&H0000D7FF,&H00000000,&H96000000,-1,0,0,0,100,100,0,0,1,5,3,5,60,60,0,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    ev = []
    if title:
        ev.append(f"Dialogue: 2,{ass_time(0.1)},{ass_time(min(3.2, dur))},Title,,0,0,0,,"
                  r"{\fad(200,300)}" + title.replace("\n", r"\N"))
    if watermark:
        ev.append(f"Dialogue: 1,{ass_time(0)},{ass_time(dur)},Watermark,,0,0,0,,{watermark}")
    for seg in segments:
        for chunk in chunk_words(seg["words"]):
            for i, w in enumerate(chunk):
                end = chunk[i + 1]["s"] if i + 1 < len(chunk) else w["e"] + 0.08
                parts = []
                for j, cw in enumerate(chunk):
                    txt = cw["w"].replace("{", "").replace("}", "")
                    if j == i:
                        parts.append(r"{\c&H00D7FF&\fscx118\fscy118}" + txt +
                                     r"{\c&HFFFFFF&\fscx100\fscy100}")
                    else:
                        parts.append(txt)
                ev.append(f"Dialogue: 3,{ass_time(w['s'])},{ass_time(end)},Caption,,0,0,0,,"
                          + " ".join(parts))
                # keyword popup: numbers / money words pop big in centre
                if re.search(r"[0-9০-৯]", w["w"]):
                    ev.append(f"Dialogue: 4,{ass_time(w['s'])},{ass_time(w['e'] + 0.25)},Popup,,0,0,0,,"
                              r"{\fad(80,150)\t(0,140,\fscx125\fscy125)}" + w["w"])
    return head + "\n".join(ev) + "\n"

def build_srt(segments):
    def ts(t):
        h = int(t // 3600); m = int(t % 3600 // 60); s = int(t % 60)
        return f"{h:02d}:{m:02d}:{s:02d},{int((t % 1) * 1000):03d}"
    out, n = [], 1
    for seg in segments:
        for chunk in chunk_words(seg["words"]):
            out.append(f"{n}\n{ts(chunk[0]['s'])} --> {ts(chunk[-1]['e'])}\n"
                       + " ".join(w["w"] for w in chunk) + "\n")
            n += 1
    return "\n".join(out)

# ---------- 4. punch-in zoom segments ----------
def zoom_segments(segments, dur):
    """Alternate zoom per sentence; merge very short sentences."""
    bounds = []
    for seg in segments:
        if bounds and seg["e"] - bounds[-1][0] < 1.6:
            bounds[-1] = (bounds[-1][0], seg["e"])
        else:
            bounds.append((seg["s"], seg["e"]))
    if not bounds:
        return [(0, dur, 1.0)]
    segs, cur = [], 0.0
    for i, (s, e) in enumerate(bounds):
        end = bounds[i + 1][0] if i + 1 < len(bounds) else dur
        segs.append((cur, end, 1.0 if i % 2 == 0 else 1.22))
        cur = end
    return segs

# ---------- main ----------
def main():
    ap = argparse.ArgumentParser(description="One-click talking-head editor")
    ap.add_argument("input")
    ap.add_argument("--title", default="")
    ap.add_argument("--script", default="")
    ap.add_argument("--music", default="")
    ap.add_argument("--watermark", default="")
    ap.add_argument("--out", default="")
    ap.add_argument("--model", default="medium", choices=["tiny", "small", "medium"])
    ap.add_argument("--no-zoom", action="store_true")
    args = ap.parse_args()

    src = os.path.abspath(args.input)
    out = os.path.abspath(args.out) if args.out else \
        os.path.splitext(src)[0] + "-edited.mp4"
    tmp = tempfile.mkdtemp(prefix="oneclick-")
    print(f"ইনপুট: {src} ({duration(src):.1f}s)", flush=True)

    cut = os.path.join(tmp, "cut.mp4")
    method = silence_cut(src, cut, tmp)
    cut_dur = duration(cut)
    print(f"সাইলেন্স কাট ({method}): {duration(src):.1f}s -> {cut_dur:.1f}s", flush=True)

    segments = rescale_timing(transcribe(cut, tmp, args.model), cut, cut_dur)
    if args.script:
        script_text = open(args.script, encoding="utf-8").read()
        segments = align_script(segments, script_text)
        print("স্ক্রিপ্ট মোড: ক্যাপশনের লেখা স্ক্রিপ্ট থেকে হুবহু", flush=True)
    else:
        print("ASR মোড: ক্যাপশন Whisper-এর শোনা থেকে", flush=True)
    for seg in segments:
        print(f"  [{seg['s']:.1f}-{seg['e']:.1f}] {seg['text']}", flush=True)

    ass_path = os.path.join(tmp, "captions.ass")
    open(ass_path, "w", encoding="utf-8").write(
        build_ass(segments, args.title, args.watermark, cut_dur))

    # video filter: punch-in segments -> concat -> ASS burn
    zsegs = [(0, cut_dur, 1.0)] if args.no_zoom else zoom_segments(segments, cut_dur)
    parts, labels = [], []
    for i, (s, e, z) in enumerate(zsegs):
        sw, sh = int(W * z) // 2 * 2, int(H * z) // 2 * 2
        parts.append(
            f"[0:v]trim={s:.3f}:{e:.3f},setpts=PTS-STARTPTS,"
            f"scale={sw}:{sh}:force_original_aspect_ratio=increase,"
            f"crop={W}:{H},fps=30,setsar=1[v{i}]")
        labels.append(f"[v{i}]")
    fc = ";".join(parts)
    fc += f";{''.join(labels)}concat=n={len(zsegs)}:v=1:a=0[vc]"
    fc += f";[vc]ass={ass_path}:fontsdir={FONT_DIR}[vout]"

    # audio filter: loudnorm voice; optional ducked music
    inputs = ["-i", cut]
    if args.music:
        inputs += ["-stream_loop", "-1", "-i", os.path.abspath(args.music)]
        fc += (";[0:a]loudnorm=I=-14:TP=-1.5:LRA=11,asplit=2[voice][sc]"
               ";[1:a]volume=0.5,atrim=0:" + f"{cut_dur:.3f}" + "[mus]"
               ";[mus][sc]sidechaincompress=threshold=0.02:ratio=12:attack=20:release=400[ducked]"
               ";[voice][ducked]amix=inputs=2:duration=first:normalize=0[aout]")
    else:
        fc += ";[0:a]loudnorm=I=-14:TP=-1.5:LRA=11[aout]"

    run(["ffmpeg", "-y"] + inputs + ["-filter_complex", fc,
         "-map", "[vout]", "-map", "[aout]",
         "-c:v", "libx264", "-preset", "medium", "-crf", "19",
         "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k",
         "-movflags", "+faststart", "-shortest", out])

    srt_path = os.path.splitext(out)[0] + ".srt"
    open(srt_path, "w", encoding="utf-8").write(build_srt(segments))
    print(f"\n✅ তৈরি: {out} ({duration(out):.1f}s, 1080x1920)")
    print(f"   SRT: {srt_path}")
    shutil.rmtree(tmp, ignore_errors=True)

if __name__ == "__main__":
    main()
